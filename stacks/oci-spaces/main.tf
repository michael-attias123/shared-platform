# An OCI space per project that declares `oci:` in projects/<name>.yaml. The platform creates the space and its
# credentials; the project fills it (its VM, NSGs, public IP) from its own repo with those credentials.
#
#   compartment <name>          child of the tenancy root, so the tenancy's $1 budget covers it
#   quota <name>-always-free    no compute but the declared Always Free shape, block storage capped
#   network                     its own VCN + public subnet, no route to Vault's VCN (network.tf)
#   bastion                     OCI Bastion on that subnet: admin shells without SSH on the internet
#   CI users                    <name>-ci manages the compartment, <name>-ci-read reads it (iam.tf)
#   Vault                       facts in kv/<name>/platform/oci, private keys in .../oci_ci and .../oci_read (vault.tf)
#
# Laptop-only: it changes tenancy IAM, which CI must never be able to do. make plan STACK=oci-spaces, then apply.

locals {
  project_dir = "${path.module}/../../projects"
  projects = {
    for f in fileset(local.project_dir, "*.yaml") :
    trimsuffix(f, ".yaml") => yamldecode(file("${local.project_dir}/${f}")) if !startswith(f, "_")
  }

  # Normalized: every key present.
  spaces = {
    for name, p in local.projects : name => {
      vcn_cidr       = p.oci.vcn_cidr
      shape          = try(p.oci.shape, "VM.Standard.E2.1.Micro")
      boot_volume_gb = try(p.oci.boot_volume_gb, 47)
      # DNS labels: letters and digits only, 15 at most.
      dns_label = substr(replace(name, "-", ""), 0, 15)
    } if try(p.oci, null) != null
  }

  # Always Free shapes a space may use. A1 is not one: QuantumOps' node holds the whole A1 allowance, and
  # going over it deletes every A1 instance in the tenancy (QuantumOps ADR 0010).
  free_shapes = {
    "VM.Standard.E2.1.Micro" = "standard-e2-micro-core-count"
  }

  availability_domain = coalesce(var.availability_domain, try(data.oci_identity_availability_domains.all.availability_domains[0].name, null))

  tags = {
    "platform-managed-by" = "opentofu"
    "platform-stack"      = "shared-platform/oci-spaces"
  }
}

check "space_declarations" {
  assert {
    condition     = alltrue([for n, s in local.spaces : contains(keys(local.free_shapes), s.shape)])
    error_message = "projects/*.yaml: oci.shape must be an Always Free shape this stack allows (${join(", ", keys(local.free_shapes))})."
  }
  assert {
    # Two micros per tenancy, and Vault runs on one.
    condition     = length([for n, s in local.spaces : n if s.shape == "VM.Standard.E2.1.Micro"]) <= 1
    error_message = "projects/*.yaml: only one space can have the micro shape (the tenancy has two; Vault uses one)."
  }
  assert {
    # Always Free block storage is 200 GB: QuantumOps 100 + Vault 50 leave 50.
    condition     = sum(concat([0], [for n, s in local.spaces : s.boot_volume_gb])) <= 50
    error_message = "projects/*.yaml: oci.boot_volume_gb adds up to more than the 50 GB of Always Free block storage left."
  }
  assert {
    condition = alltrue([
      for n, s in local.spaces :
      !(cidrcontains(s.vcn_cidr, cidrhost(var.platform_vcn_cidr, 0)) || cidrcontains(var.platform_vcn_cidr, cidrhost(s.vcn_cidr, 0)))
    ])
    error_message = "projects/*.yaml: oci.vcn_cidr must not overlap Vault's VCN (${var.platform_vcn_cidr})."
  }
}

data "oci_identity_availability_domains" "all" {
  compartment_id = var.tenancy_ocid
}

resource "oci_identity_compartment" "space" {
  for_each = local.spaces

  compartment_id = var.tenancy_ocid
  name           = each.key
  description    = "${each.key}'s own resources: the space comes from shared-platform (stacks/oci-spaces), the contents from the project's repo"
  enable_delete  = true
  freeform_tags  = merge(local.tags, { "platform-project" = each.key })
}

# Statements run in order and a later one wins, so this is an allowlist: zero every compute core, then allow
# the one free shape. The boot volume is block storage.
resource "oci_limits_quota" "always_free" {
  for_each = local.spaces

  compartment_id = var.tenancy_ocid
  name           = "${each.key}-always-free"
  description    = "Keeps compartment ${each.key} inside the Always Free tier"
  statements = [
    "zero compute-core quotas in compartment ${oci_identity_compartment.space[each.key].name}",
    "set compute-core quota ${local.free_shapes[each.value.shape]} to 1 in compartment ${oci_identity_compartment.space[each.key].name}",
    "set block-storage quota total-storage-gb to ${each.value.boot_volume_gb} in compartment ${oci_identity_compartment.space[each.key].name}",
  ]
  freeform_tags = local.tags
}

# Admin shell without opening SSH to the internet: short-lived OCI Bastion sessions (free). The project's VM
# enables the Bastion agent plugin and allows TCP 22 from the VCN's range only.
resource "oci_bastion_bastion" "space" {
  for_each = local.spaces

  compartment_id               = oci_identity_compartment.space[each.key].id
  bastion_type                 = "STANDARD"
  name                         = "${each.value.dns_label}bastion"
  target_subnet_id             = oci_core_subnet.public[each.key].id
  client_cidr_block_allow_list = ["0.0.0.0/0"] # sessions still need an admin's OCI API key
  max_session_ttl_in_seconds   = 10800
  freeform_tags                = local.tags
}
