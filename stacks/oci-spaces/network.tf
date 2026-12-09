# The region allows two VCNs and both are taken (Vault's platform-vcn, QuantumOps' qops-vcn), so a space is a
# subnet of Vault's VCN, created in the space's own compartment with its own route table and security list.
# Subnets of one VCN route to each other; what keeps them apart is that each side opens only what it must:
#   - Vault (stacks/vault-server) allows SSH only from its own subnet, and 443 from anywhere (it's public anyway);
#   - the space's security list allows nothing inbound; the project opens what its VM serves with its own NSGs
#     (e.g. 443 from anywhere, 22 from its subnet for the Bastion).
# The project's CI can't create or change subnets, route tables, gateways or Vault's VNICs (iam.tf).

# Found by name at plan time (stacks/vault-server makes them), unless var.platform_network gives them (tests).
data "oci_identity_compartments" "platform" {
  count          = var.platform_network == null ? 1 : 0
  compartment_id = var.tenancy_ocid
  name           = var.platform_compartment
  state          = "ACTIVE"
}

data "oci_core_vcns" "platform" {
  count          = var.platform_network == null ? 1 : 0
  compartment_id = data.oci_identity_compartments.platform[0].compartments[0].id
  display_name   = "platform-vcn"
  state          = "AVAILABLE"
}

data "oci_core_internet_gateways" "platform" {
  count          = var.platform_network == null ? 1 : 0
  compartment_id = data.oci_identity_compartments.platform[0].compartments[0].id
  vcn_id         = data.oci_core_vcns.platform[0].virtual_networks[0].id
  display_name   = "platform-igw"
}

data "oci_core_subnets" "vault" {
  count          = var.platform_network == null ? 1 : 0
  compartment_id = data.oci_identity_compartments.platform[0].compartments[0].id
  vcn_id         = data.oci_core_vcns.platform[0].virtual_networks[0].id
  display_name   = "platform-public"
}

locals {
  platform = var.platform_network != null ? var.platform_network : {
    compartment_id    = data.oci_identity_compartments.platform[0].compartments[0].id
    vcn_id            = data.oci_core_vcns.platform[0].virtual_networks[0].id
    vcn_cidr          = data.oci_core_vcns.platform[0].virtual_networks[0].cidr_blocks[0]
    igw_id            = data.oci_core_internet_gateways.platform[0].gateways[0].id
    vault_subnet_cidr = data.oci_core_subnets.vault[0].subnets[0].cidr_block
  }
  platform_compartment_id = local.platform.compartment_id
  platform_vcn_id         = local.platform.vcn_id
  platform_vcn_cidr       = local.platform.vcn_cidr
  platform_igw_id         = local.platform.igw_id
  vault_subnet_cidr       = local.platform.vault_subnet_cidr
}

resource "oci_core_route_table" "public" {
  for_each = local.spaces

  compartment_id = oci_identity_compartment.space[each.key].id
  vcn_id         = local.platform_vcn_id
  display_name   = "${each.key}-public"
  freeform_tags  = local.tags

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = local.platform_igw_id
  }
}

resource "oci_core_security_list" "egress" {
  for_each = local.spaces

  compartment_id = oci_identity_compartment.space[each.key].id
  vcn_id         = local.platform_vcn_id
  display_name   = "${each.key}-egress-only"
  freeform_tags  = local.tags

  egress_security_rules {
    description = "all outbound (packages, image pulls, Let's Encrypt, Vault, OCI APIs)"
    destination = "0.0.0.0/0"
    protocol    = "all"
  }
}

resource "oci_core_subnet" "public" {
  for_each = local.spaces

  compartment_id    = oci_identity_compartment.space[each.key].id
  vcn_id            = local.platform_vcn_id
  cidr_block        = each.value.subnet_cidr
  display_name      = "${each.key}-public"
  dns_label         = each.value.dns_label
  route_table_id    = oci_core_route_table.public[each.key].id
  security_list_ids = [oci_core_security_list.egress[each.key].id]
  freeform_tags     = local.tags
}
