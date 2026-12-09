# One VCN per space with one public subnet, and no peering or route to Vault's VCN. The subnet's security list
# allows outbound traffic only; the project opens what its VM serves with its own NSGs (e.g. 443 from anywhere,
# 22 from the VCN range for Bastion).

resource "oci_core_vcn" "space" {
  for_each = local.spaces

  compartment_id = oci_identity_compartment.space[each.key].id
  cidr_blocks    = [each.value.vcn_cidr]
  display_name   = "${each.key}-vcn"
  dns_label      = each.value.dns_label
  freeform_tags  = local.tags
}

resource "oci_core_internet_gateway" "space" {
  for_each = local.spaces

  compartment_id = oci_identity_compartment.space[each.key].id
  vcn_id         = oci_core_vcn.space[each.key].id
  display_name   = "${each.key}-igw"
  enabled        = true
  freeform_tags  = local.tags
}

resource "oci_core_route_table" "public" {
  for_each = local.spaces

  compartment_id = oci_identity_compartment.space[each.key].id
  vcn_id         = oci_core_vcn.space[each.key].id
  display_name   = "${each.key}-public"
  freeform_tags  = local.tags

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.space[each.key].id
  }
}

# The VCN's default list allows SSH from anywhere; take it over and leave it empty (it's unused).
resource "oci_core_default_security_list" "default" {
  for_each = local.spaces

  manage_default_resource_id = oci_core_vcn.space[each.key].default_security_list_id
  display_name               = "${each.key}-default-unused-empty"
  freeform_tags              = local.tags
}

resource "oci_core_security_list" "egress" {
  for_each = local.spaces

  compartment_id = oci_identity_compartment.space[each.key].id
  vcn_id         = oci_core_vcn.space[each.key].id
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
  vcn_id            = oci_core_vcn.space[each.key].id
  cidr_block        = cidrsubnet(each.value.vcn_cidr, 8, 1)
  display_name      = "${each.key}-public"
  dns_label         = "public"
  route_table_id    = oci_core_route_table.public[each.key].id
  security_list_ids = [oci_core_security_list.egress[each.key].id]
  freeform_tags     = local.tags
}
