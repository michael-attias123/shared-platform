# The handoff (docs/ROADMAP.md, ownership rule 3): what the project's tofu needs, under kv/<name>/platform/.
#   platform/oci       facts, plus both users' OCIDs and key fingerprints (none of it secret)
#   platform/oci_ci    private_key of <name>-ci       (the project's main role only)
#   platform/oci_read  private_key of <name>-ci-read  (the branch role may read it)
# The private keys go through write-only attributes: read from key_dir at apply, never stored in state or plans.
# A new key file changes the version and rewrites the secret.

resource "vault_kv_secret_v2" "facts" {
  for_each = local.spaces

  mount = "kv"
  name  = "${each.key}/platform/oci"
  data_json = jsonencode({
    region              = var.region
    tenancy_ocid        = var.tenancy_ocid
    compartment_ocid    = oci_identity_compartment.space[each.key].id
    vcn_ocid            = local.platform_vcn_id
    vcn_cidr            = local.platform_vcn_cidr
    subnet_ocid         = oci_core_subnet.public[each.key].id
    subnet_cidr         = each.value.subnet_cidr
    availability_domain = local.availability_domain
    bastion_ocid        = oci_bastion_bastion.space[each.key].id
    shape               = each.value.shape
    boot_volume_gb      = tostring(each.value.boot_volume_gb)
    ci_user_ocid        = oci_identity_user.ci["${each.key}-ci"].id
    ci_fingerprint      = oci_identity_api_key.ci["${each.key}-ci"].fingerprint
    read_user_ocid      = oci_identity_user.ci["${each.key}-ci-read"].id
    read_fingerprint    = oci_identity_api_key.ci["${each.key}-ci-read"].fingerprint
  })
}

resource "vault_kv_secret_v2" "key" {
  for_each = local.ci_users

  mount = "kv"
  name  = "${each.value.project}/platform/${each.value.kind}"
  data_json_wo = jsonencode({
    private_key = file("${var.key_dir}/${each.key}.pem")
  })
  # Any number that changes with the key pair; the public key isn't secret, so its hash can be the version.
  data_json_wo_version = parseint(substr(sha256(trimspace(file("${var.key_dir}/${each.key}.pub"))), 0, 7), 16)

  # Written once the key is registered, so CI never finds a key OCI doesn't know yet.
  depends_on = [oci_identity_api_key.ci]
}
