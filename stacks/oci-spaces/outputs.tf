output "spaces" {
  description = "Per project: compartment, subnet, bastion, and where its facts and keys are in Vault."
  value = {
    for name, s in local.spaces : name => {
      compartment_ocid = oci_identity_compartment.space[name].id
      subnet_ocid      = oci_core_subnet.public[name].id
      bastion_ocid     = oci_bastion_bastion.space[name].id
      vault_paths      = ["kv/${name}/platform/oci", "kv/${name}/platform/oci_ci", "kv/${name}/platform/oci_read"]
    }
  }
}
