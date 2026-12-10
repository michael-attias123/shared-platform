# Offline checks with mocked providers (CI; no credentials). The projects are the repo's real projects/*.yaml;
# tests/keys holds placeholder text in place of the API key pairs. platform_network stands in for Vault's:
# VCN 10.30.0.0/16, Vault's subnet 10.30.1.0/24.

mock_provider "oci" {
  mock_resource "oci_identity_compartment" {
    defaults = {
      id = "ocid1.compartment.oc1..test"
    }
  }
  mock_data "oci_identity_user" {
    defaults = {
      email = "owner@example.com"
    }
  }
}

mock_provider "vault" {}

variables {
  region              = "test-region-1"
  tenancy_ocid        = "ocid1.tenancy.oc1..test"
  admin_user_ocid     = "ocid1.user.oc1..admin"
  state_passphrase    = "test-passphrase-not-secret"
  key_dir             = "tests/keys"
  availability_domain = "Abcd:TEST-REGION-1-AD-1"
  platform_network = {
    compartment_id    = "ocid1.compartment.oc1..platform"
    vcn_id            = "ocid1.vcn.oc1..platform"
    vcn_cidr          = "10.30.0.0/16"
    igw_id            = "ocid1.internetgateway.oc1..platform"
    vault_subnet_cidr = "10.30.1.0/24"
  }
}

run "luz_space" {
  command = apply

  assert {
    condition     = keys(local.spaces) == ["luz"]
    error_message = "Only projects that declare oci: get a space."
  }
  assert {
    condition     = oci_identity_compartment.space["luz"].compartment_id == "ocid1.tenancy.oc1..test"
    error_message = "A space is a child of the tenancy root, inside the tenancy's budget."
  }
  assert {
    condition = oci_limits_quota.always_free["luz"].statements == tolist([
      "zero compute-core quotas in compartment luz",
      "set compute-core quota standard-e2-micro-core-count to 1 in compartment luz",
      "set block-storage quota total-storage-gb to 50 in compartment luz",
    ])
    error_message = "The quota allows one micro core and the declared boot volume, after zeroing all compute (order matters)."
  }
  assert {
    condition = (
      oci_core_subnet.public["luz"].cidr_block == "10.30.2.0/24" &&
      oci_core_subnet.public["luz"].vcn_id == "ocid1.vcn.oc1..platform" &&
      oci_core_subnet.public["luz"].compartment_id == "ocid1.compartment.oc1..test"
    )
    error_message = "The space's subnet is in Vault's VCN, in the space's own compartment."
  }
  assert {
    condition     = one(oci_core_route_table.public["luz"].route_rules).network_entity_id == "ocid1.internetgateway.oc1..platform"
    error_message = "The space routes out through Vault's internet gateway."
  }
  assert {
    condition     = length(oci_core_security_list.egress["luz"].ingress_security_rules) == 0
    error_message = "The platform opens nothing inbound; the project's NSGs do."
  }
}

run "ci_users_are_scoped" {
  command = apply

  assert {
    condition = alltrue([
      for k, p in oci_identity_policy.ci : alltrue([
        for s in p.statements :
        endswith(s, "in compartment id ocid1.compartment.oc1..test") || contains(["Allow group luz-ci to use vcns in compartment id ocid1.compartment.oc1..platform", "Allow group luz-ci to manage vcns in compartment id ocid1.compartment.oc1..platform where any {request.permission = 'VCN_ATTACH', request.permission = 'VCN_DETACH'}"], s)
      ])
    ])
    error_message = "Every CI statement is limited to the space's compartment, except attaching to Vault's VCN."
  }
  assert {
    condition     = alltrue([for s in ["Allow group luz-ci to use vcns in compartment id ocid1.compartment.oc1..platform", "Allow group luz-ci to manage vcns in compartment id ocid1.compartment.oc1..platform where any {request.permission = 'VCN_ATTACH', request.permission = 'VCN_DETACH'}"] : contains(oci_identity_policy.ci["luz-ci"].statements, s)])
    error_message = "The main CI user can attach NSGs to Vault's VCN."
  }
  assert {
    condition     = oci_identity_policy.ci["luz-ci-read"].statements == tolist(["Allow group luz-ci-read to read all-resources in compartment id ocid1.compartment.oc1..test"])
    error_message = "The branch user only reads."
  }
  assert {
    condition     = !anytrue([for s in oci_identity_policy.ci["luz-ci"].statements : strcontains(s, "manage virtual-network-family") || strcontains(s, "all-resources") || (strcontains(s, "manage vcns") && !endswith(s, "where any {request.permission = 'VCN_ATTACH', request.permission = 'VCN_DETACH'}")) || strcontains(s, "manage subnets")])
    error_message = "The main CI user can't change the platform's network or anything beyond its VM."
  }
  assert {
    condition     = alltrue([for k, c in oci_identity_user_capabilities_management.ci : c.can_use_api_keys && !c.can_use_console_password && !c.can_use_customer_secret_keys && !c.can_use_auth_tokens])
    error_message = "CI users get an API key and nothing else."
  }
  assert {
    condition     = oci_identity_user.ci["luz-ci"].email == "owner+luz-ci@example.com" && oci_identity_user.ci["luz-ci-read"].email == "owner+luz-ci-read@example.com"
    error_message = "Each CI user gets the admin's email, tagged with its name."
  }
}

run "vault_handoff" {
  command = apply

  assert {
    condition     = vault_kv_secret_v2.facts["luz"].name == "luz/platform/oci" && vault_kv_secret_v2.key["luz-ci"].name == "luz/platform/oci_ci" && vault_kv_secret_v2.key["luz-ci-read"].name == "luz/platform/oci_read"
    error_message = "Facts and keys go under kv/<project>/platform/."
  }
  assert {
    condition     = !strcontains(vault_kv_secret_v2.facts["luz"].data_json, "private")
    error_message = "The facts carry no private key."
  }
  assert {
    condition     = jsondecode(vault_kv_secret_v2.facts["luz"].data_json).shape == "VM.Standard.E2.1.Micro"
    error_message = "The facts name the declared shape."
  }
  assert {
    condition     = jsondecode(vault_kv_secret_v2.facts["luz"].data_json).subnet_cidr == "10.30.2.0/24" && jsondecode(vault_kv_secret_v2.facts["luz"].data_json).vcn_cidr == "10.30.0.0/16"
    error_message = "The facts give the subnet's range (for the project's NSGs) and the VCN's."
  }
}

run "overlap_with_vault_subnet_is_refused" {
  command = plan
  variables {
    platform_network = {
      compartment_id    = "ocid1.compartment.oc1..platform"
      vcn_id            = "ocid1.vcn.oc1..platform"
      vcn_cidr          = "10.30.0.0/16"
      igw_id            = "ocid1.internetgateway.oc1..platform"
      vault_subnet_cidr = "10.30.0.0/22"
    }
  }
  expect_failures = [check.space_declarations]
}

run "subnet_outside_vault_vcn_is_refused" {
  command = plan
  variables {
    platform_network = {
      compartment_id    = "ocid1.compartment.oc1..platform"
      vcn_id            = "ocid1.vcn.oc1..platform"
      vcn_cidr          = "10.40.0.0/16"
      igw_id            = "ocid1.internetgateway.oc1..platform"
      vault_subnet_cidr = "10.40.1.0/24"
    }
  }
  expect_failures = [check.space_declarations]
}

run "run_command_for_own_instances_only" {
  command = apply

  assert {
    condition     = oci_identity_dynamic_group.instances["luz"].matching_rule == "ALL {instance.compartment.id = 'ocid1.compartment.oc1..test'}"
    error_message = "The dynamic group holds only the space's instances."
  }
  assert {
    condition     = oci_identity_policy.instances["luz"].statements == tolist(["Allow dynamic-group luz-instances to use instance-agent-command-execution-family in compartment id ocid1.compartment.oc1..test where request.instance.id = target.instance.id"])
    error_message = "A VM fetches only its own Run Commands, and nothing else."
  }
  assert {
    condition     = !anytrue([for k, p in oci_identity_policy.ci : anytrue([for s in p.statements : strcontains(s, "instance-agent-command")])])
    error_message = "No CI user can create Run Commands."
  }
}
