# =============================================================================
# #2009 Cloudflare One as a mesh transport for the owner's devices
# Declaration: terraform.json .zero_trust.device_mesh (Fable decision 2026-12-14)
#
# A dedicated WARP device profile in INCLUDE mode, matched to the owner identity
# only: the device sends ONLY the fleet meshes through Cloudflare One, everything
# else leaves locally. Those networks are routed into tunnel fleet-edge (warp-
# routing on, cloudflared on oci-apps reaches them over WireGuard). The three
# fleet zones resolve on the mesh resolver (local-domain fallback). Enrolment is
# limited to the owner: the Cloudflare-managed WARP enrolment app (created by
# Cloudflare, never by code) is adopted by import and given the owner policy.
#
# NOT touched: the default profile (zt_warp_default) and its excludes
# (zt_warp_exclude) in zero-trust-adopted.tf. Free plan only.
#
# GATED: nothing here exists unless .zero_trust.device_mesh.enabled is true, or a
# PLAN previews it with var.zt_device_mesh = "true" (cf-zero-trust
# workflow_dispatch mode=plan device_mesh=true). The pilot refuses mode=apply
# while the declaration is still disabled. Guard: 9_others/test/test_zt_device_mesh_2009.sh
# =============================================================================

variable "zt_device_mesh" {
  type    = string
  default = ""
}

locals {
  zt_dm      = local.zt.device_mesh
  zt_dm_n    = (local.zt_n == 1 && (try(local.zt_dm.enabled, false) || var.zt_device_mesh == "true")) ? 1 : 0
  zt_dm_inc  = [for s in local.zt_dm.include : {
    address     = split("|", s)[0]
    description = length(split("|", s)) > 1 ? split("|", s)[1] : null
  }]
  zt_dm_nets = { for i in local.zt_dm_inc : i.address => i }
  zt_dm_imp  = { for i in range(local.zt_dm_n) : tostring(i) => i }
}

# Owner-only profile. match = Cloudflare wirefilter on the enrolled identity.
resource "cloudflare_zero_trust_device_profiles" "zt_dm_owner" {
  count                 = local.zt_dm_n
  account_id            = local.config.account_id
  name                  = local.zt_dm.profile.name
  description           = local.zt_dm.profile.description
  precedence            = local.zt_dm.profile.precedence
  match                 = join(" or ", [for e in local.zt.identity.owner_emails : "identity.email == \"${e}\""])
  default               = false
  enabled               = true
  allow_mode_switch     = false
  allow_updates         = false
  allowed_to_leave      = true
  auto_connect          = 0
  captive_portal        = 180
  disable_auto_fallback = false
  exclude_office_ips    = false
  service_mode_v2_mode  = "warp"
  switch_locked         = false
  tunnel_protocol       = "masque"
}

resource "cloudflare_zero_trust_split_tunnel" "zt_dm_include" {
  count      = local.zt_dm_n
  account_id = local.config.account_id
  policy_id  = cloudflare_zero_trust_device_profiles.zt_dm_owner[0].id
  mode       = "include"
  dynamic "tunnels" {
    for_each = local.zt_dm_inc
    content {
      address     = tunnels.value.address
      description = tunnels.value.description
    }
  }
}

resource "cloudflare_zero_trust_local_fallback_domain" "zt_dm_fallback" {
  count      = local.zt_dm_n
  account_id = local.config.account_id
  policy_id  = cloudflare_zero_trust_device_profiles.zt_dm_owner[0].id
  dynamic "domains" {
    for_each = local.zt_dm.fallback_domains
    content {
      suffix      = domains.value
      description = "#2009 fleet zone on the mesh resolver"
      dns_server  = local.zt_dm.fallback_dns
    }
  }
}

# The same networks enter the fleet through tunnel fleet-edge (warp-routing in zero-trust.tf).
resource "cloudflare_zero_trust_tunnel_route" "zt_dm_route" {
  for_each           = local.zt_dm_n == 1 ? local.zt_dm_nets : {}
  account_id         = local.config.account_id
  tunnel_id          = cloudflare_zero_trust_tunnel_cloudflared.zt_fleet.id
  network            = each.key
  comment            = "#2009 ${coalesce(each.value.description, each.key)}"
  virtual_network_id = cloudflare_zero_trust_tunnel_virtual_network.zt_vnet[0].id
}

# Owner-only enrolment: adopt the Cloudflare-managed WARP app (domain <auth_domain>/warp).
data "cloudflare_zero_trust_access_application" "zt_dm_warp" {
  count      = local.zt_dm_n
  account_id = local.config.account_id
  domain     = "${local.zt_ad.org.auth_domain}/warp"
}

resource "cloudflare_zero_trust_access_application" "zt_dm_warp" {
  count            = local.zt_dm_n
  account_id       = local.config.account_id
  name             = data.cloudflare_zero_trust_access_application.zt_dm_warp[0].name
  type             = "warp"
  session_duration = local.zt.identity.session_duration
  allowed_idps     = [cloudflare_zero_trust_access_identity_provider.zt_otp[0].id]
  policies         = [cloudflare_zero_trust_access_policy.zt_owner[0].id]
}

import {
  for_each = local.zt_dm_imp
  to       = cloudflare_zero_trust_access_application.zt_dm_warp[each.value]
  id       = "account/${local.config.account_id}/${data.cloudflare_zero_trust_access_application.zt_dm_warp[each.value].id}"
}
