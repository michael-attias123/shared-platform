# Offline checks with mocked providers (CI; no credentials). The projects are the repo's real projects/*.yaml;
# tests/keys holds placeholder text in place of the API key pairs.

mock_provider "oci" {
  mock_resource "oci_identity_compartment" {
    defaults = {
      id = "ocid1.compartment.oc1..test"
    }
  }
}

mock_provider "vault" {}

variables {
  region              = "test-region-1"
  tenancy_ocid        = "ocid1.tenancy.oc1..test"
  state_passphrase    = "test-passphrase-not-secret"
  key_dir             = "tests/keys"
  availability_domain = "Abcd:TEST-REGION-1-AD-1"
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
      "set block-storage quota total-storage-gb to 47 in compartment luz",
    ])
    error_message = "The quota allows one micro core and the declared boot volume, after zeroing all compute (order matters)."
  }
  assert {
    condition     = oci_core_subnet.public["luz"].cidr_block == "10.31.1.0/24"
    error_message = "The space's subnet comes from its own VCN range."
  }
  assert {
    condition     = length(oci_core_default_security_list.default["luz"].ingress_security_rules) == 0 && length(oci_core_security_list.egress["luz"].ingress_security_rules) == 0
    error_message = "The platform opens nothing inbound; the project's NSGs do."
  }
}

run "ci_users_are_scoped" {
  command = apply

  assert {
    condition     = alltrue([for k, p in oci_identity_policy.ci : alltrue([for s in p.statements : endswith(s, "in compartment id ocid1.compartment.oc1..test")])])
    error_message = "Every CI statement is limited to the space's compartment."
  }
  assert {
    condition     = oci_identity_policy.ci["luz-ci-read"].statements == tolist(["Allow group luz-ci-read to read all-resources in compartment id ocid1.compartment.oc1..test"])
    error_message = "The branch user only reads."
  }
  assert {
    condition     = !anytrue([for s in oci_identity_policy.ci["luz-ci"].statements : strcontains(s, "manage virtual-network-family") || strcontains(s, "all-resources")])
    error_message = "The main CI user can't change the platform's network or anything beyond its VM."
  }
  assert {
    condition     = alltrue([for k, c in oci_identity_user_capabilities_management.ci : c.can_use_api_keys && !c.can_use_console_password && !c.can_use_customer_secret_keys && !c.can_use_auth_tokens])
    error_message = "CI users get an API key and nothing else."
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
}

run "overlapping_vcn_is_refused" {
  command = plan
  variables {
    platform_vcn_cidr = "10.31.0.0/16"
  }
  expect_failures = [check.space_declarations]
}
