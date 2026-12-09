# scripts/tofu.sh sets region, tenancy_ocid, admin_user_ocid and oci_profile from ~/.oci/config, state_passphrase from the local
# state env file, and key_dir. Nothing here is committed with a value.

variable "region" {
  description = "OCI home region (Always Free compute exists only there)."
  type        = string
}

variable "tenancy_ocid" {
  description = "Tenancy OCID (from ~/.oci/config)."
  type        = string
}

variable "oci_profile" {
  description = "Profile in ~/.oci/config: a tenancy admin, since this stack creates users, groups and policies."
  type        = string
  default     = "DEFAULT"
}

variable "state_passphrase" {
  description = "Encrypts OpenTofu state and plans (shared by every stack in the bucket)."
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.state_passphrase) >= 16
    error_message = "state_passphrase must be at least 16 characters."
  }
}

variable "key_dir" {
  description = <<-EOT
    Where scripts/oci-keys.sh keeps each CI user's API key pair: <project>-ci.pem/.pub and <project>-ci-read.pem/.pub.
    The public keys are registered with OCI; the private keys go to Vault through write-only attributes, so they
    are in neither state nor plans.
  EOT
  type        = string
}

variable "availability_domain" {
  description = "Availability domain for every space. Default (null): the first one (home regions with one AD)."
  type        = string
  default     = null
}

variable "platform_compartment" {
  description = "The compartment of Vault's VCN (stacks/vault-server): every space's subnet goes in that VCN."
  type        = string
  default     = "platform"
}

variable "admin_user_ocid" {
  description = <<-EOT
    The admin running this (from ~/.oci/config). OCI needs an email for every user: each CI user gets the admin's
    address with +<user> added (you+luz-ci@...), read at plan time so it never sits in the repo.
  EOT
  type        = string
}

variable "platform_network" {
  description = "Vault's network, given instead of looked up (tests). Default (null): found by name in var.platform_compartment."
  type = object({
    compartment_id    = string
    vcn_id            = string
    vcn_cidr          = string
    igw_id            = string
    vault_subnet_cidr = string
  })
  default = null
}
