# Two API-key-only users per space, each in its own group:
#   <name>-ci       the project's main-branch CI: creates and changes the VM, its volumes, NSGs and public IP.
#                   It can use the platform's network (attach VNICs) but not change its VCN, subnet or routes.
#   <name>-ci-read  branch plans: reads the compartment, changes nothing.
# The policies sit on the tenancy and name the compartment by OCID, so renaming it can't widen them.

locals {
  ci_users = merge([
    for name, s in local.spaces : {
      "${name}-ci" = {
        project = name
        kind    = "oci_ci"
        statements = [
          "manage instance-family in compartment id %s",
          "manage volume-family in compartment id %s",
          "manage public-ips in compartment id %s",
          "manage network-security-groups in compartment id %s",
          "use virtual-network-family in compartment id %s",
        ]
      }
      "${name}-ci-read" = {
        project    = name
        kind       = "oci_read"
        statements = ["read all-resources in compartment id %s"]
      }
    }
  ]...)
}

resource "oci_identity_user" "ci" {
  for_each = local.ci_users

  compartment_id = var.tenancy_ocid
  name           = each.key
  description    = "CI of ${each.value.project} (${each.value.kind}): API key only, scoped to compartment ${each.value.project}"
  freeform_tags  = local.tags
}

# An API key and nothing else: no console password, auth tokens, S3 keys or SMTP credentials.
resource "oci_identity_user_capabilities_management" "ci" {
  for_each = local.ci_users

  user_id                      = oci_identity_user.ci[each.key].id
  can_use_api_keys             = true
  can_use_auth_tokens          = false
  can_use_console_password     = false
  can_use_customer_secret_keys = false
  can_use_smtp_credentials     = false
}

resource "oci_identity_group" "ci" {
  for_each = local.ci_users

  compartment_id = var.tenancy_ocid
  name           = each.key
  description    = "Holds only the user ${each.key}"
  freeform_tags  = local.tags
}

resource "oci_identity_user_group_membership" "ci" {
  for_each = local.ci_users

  group_id = oci_identity_group.ci[each.key].id
  user_id  = oci_identity_user.ci[each.key].id
}

resource "oci_identity_policy" "ci" {
  for_each = local.ci_users

  compartment_id = var.tenancy_ocid
  name           = each.key
  description    = "What ${each.key} may do, only in compartment ${each.value.project}"
  statements = [
    for s in each.value.statements :
    "Allow group ${oci_identity_group.ci[each.key].name} to ${format(s, oci_identity_compartment.space[each.value.project].id)}"
  ]
  freeform_tags = local.tags
}

# The public half of the pair scripts/oci-keys.sh made. Replacing the file rotates the key.
resource "oci_identity_api_key" "ci" {
  for_each = local.ci_users

  user_id   = oci_identity_user.ci[each.key].id
  key_value = trimspace(file("${var.key_dir}/${each.key}.pub"))

  lifecycle {
    precondition {
      condition     = fileexists("${var.key_dir}/${each.key}.pub") && fileexists("${var.key_dir}/${each.key}.pem")
      error_message = "No key pair for ${each.key} in ${var.key_dir}. Run: make oci-keys PROJECT=${each.value.project}"
    }
  }
}
