# Two API-key-only users per space, each in its own group:
#   <name>-ci       the project's main-branch CI: creates and changes the VM, its volumes, NSGs and public IP.
#                   It can use its subnet (attach VNICs) but not create or change subnets, routes or gateways.
#                   Its NSGs sit on Vault's VCN: creating or deleting one takes VCN_ATTACH / VCN_DETACH there, which
#                   only "manage vcns" grants, so it gets manage limited to exactly those two permissions
#                   (no VCN_UPDATE, VCN_DELETE or VCN_CREATE) on top of "use vcns" (read).
#   <name>-ci-read  branch plans: reads the compartment, changes nothing.
# The policies sit on the tenancy and name compartments by OCID, so renaming one can't widen them.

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
        platform_statements = [
          "use vcns in compartment id %s",
          "manage vcns in compartment id %s where any {request.permission = 'VCN_ATTACH', request.permission = 'VCN_DETACH'}",
        ]
      }
      "${name}-ci-read" = {
        project             = name
        kind                = "oci_read"
        statements          = ["read all-resources in compartment id %s"]
        platform_statements = []
      }
    }
  ]...)
}

# OCI wants an email for every user (identity domains). The admin's own, tagged: you+luz-ci@example.com.
data "oci_identity_user" "admin" {
  user_id = var.admin_user_ocid
}

resource "oci_identity_user" "ci" {
  for_each = local.ci_users

  compartment_id = var.tenancy_ocid
  name           = each.key
  description    = "CI of ${each.value.project} (${each.value.kind}): API key only, scoped to compartment ${each.value.project}"
  email          = replace(data.oci_identity_user.admin.email, "@", "+${each.key}@")
  freeform_tags  = local.tags

  lifecycle {
    precondition {
      condition     = strcontains(coalesce(data.oci_identity_user.admin.email, "none"), "@")
      error_message = "The admin user (admin_user_ocid) has no email to tag for the CI users."
    }
  }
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
  statements = concat(
    [for s in each.value.statements : "Allow group ${oci_identity_group.ci[each.key].name} to ${format(s, oci_identity_compartment.space[each.value.project].id)}"],
    [for s in each.value.platform_statements : "Allow group ${oci_identity_group.ci[each.key].name} to ${format(s, local.platform_compartment_id)}"],
  )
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

# The space's own instances, for OCI Run Command: the agent on a VM fetches the commands an admin created for that
# VM and returns their output. Creating commands takes instance-agent-command-family, which neither CI user has
# (instance-family doesn't include it), so only tenancy admins can run anything on the VM this way.
resource "oci_identity_dynamic_group" "instances" {
  for_each = local.spaces

  compartment_id = var.tenancy_ocid
  name           = "${each.key}-instances"
  description    = "Instances in compartment ${each.key}"
  matching_rule  = "ALL {instance.compartment.id = '${oci_identity_compartment.space[each.key].id}'}"
  freeform_tags  = local.tags
}

resource "oci_identity_policy" "instances" {
  for_each = local.spaces

  compartment_id = var.tenancy_ocid
  name           = "${each.key}-instances"
  description    = "What instances in compartment ${each.key} may do: fetch their own Run Commands"
  statements = [
    "Allow dynamic-group ${oci_identity_dynamic_group.instances[each.key].name} to use instance-agent-command-execution-family in compartment id ${oci_identity_compartment.space[each.key].id} where request.instance.id = target.instance.id",
  ]
  freeform_tags = local.tags
}
