# OPNsense Firewall Configuration
#
# This file manages firewall aliases and rules via Terraform.
# Changes here will be applied to your OPNsense router.

# =============================================================================
# WireGuard VPN (Mullvad)
# =============================================================================
# WireGuard client configuration for Mullvad VPN.
# Note: WireGuard is built into OPNsense 24.1.2+ (no plugin needed).
#
# MANUAL STEPS REQUIRED after terraform apply:
# 1. Interfaces > Assignments: Add wg0 as WAN_MULLVAD
# 2. Enable the interface with IP from Mullvad (e.g., 10.x.x.x/32)
# 3. System > Gateways > Add: Create Mullvad_VPNV4 gateway pointing to WAN_MULLVAD
# 4. System > Gateways > Add: Mullvad_VPNV6 on WAN_MULLVAD, IPv6, address = the
#    other address in the tunnel's IPv6 /127 pair (created via API 2026-12-04)
# 5. Backup tunnel (wg1, assigned as opt5 / WAN_MULLVAD_B), gateways created via API:
#    Mullvad_B_VPNV4 10.74.127.54 (far gateway), Mullvad_B_VPNV6 = other half of /127
# 6. All four VPN gateways have monitoring ON with distinct monitor IPs that are
#    only reachable through their own tunnel (each gets a host route):
#    A: 9.9.9.10 / 2620:fe::10   B: 149.112.112.10 / 2620:fe::fe:10
#    Don't reuse these anywhere else.
# 7. System > Gateways > Group: Mullvad_Failover_V4 / _V6 = A tier 1, B tier 2,
#    every other gateway (incl. WAN) Never, trigger Member down. No WAN, ever:
#    if both tunnels die, traffic stops (kill switch) instead of leaking.

locals {
  # Set on every VPN-routed rule; vpn_kill_switch drops anything with it on WAN
  vpn_kill_switch_tag = "NO_WAN_EGRESS"
  adguard_vip         = "192.168.1.53" # keepalived VIP across the AdGuard nodes
}

resource "opnsense_wireguard_client" "mullvad_peer" {
  name           = "mullvad-server"
  enabled        = true
  public_key     = data.vault_kv_secret_v2.mullvad.data["server_pubkey"]
  tunnel_address = ["0.0.0.0/0", "::/0"] # Route all traffic
  server_address = data.vault_kv_secret_v2.mullvad.data["server"]
  server_port    = 51820
  keep_alive     = 25
}

resource "opnsense_wireguard_server" "mullvad" {
  name        = "mullvad"
  enabled     = true
  private_key = data.vault_kv_secret_v2.mullvad.data["private_key"]
  public_key  = data.vault_kv_secret_v2.mullvad.data["public_key"]
  # IPv6 uses /127 so the Mullvad_VPNV6 gateway (the other address in the pair) is on-link
  tunnel_address = [for a in split(",", data.vault_kv_secret_v2.mullvad.data["address"]) : replace(trimspace(a), "/128", "/127")]
  peers          = [opnsense_wireguard_client.mullvad_peer.id]
  port           = 51820
  mtu            = 1420        # WireGuard overhead is ~60-80 bytes (1500 - 80 = 1420)
  disable_routes = true        # Required for policy-based routing
  gateway        = "10.64.0.1" # Mullvad_VPNV4 gateway (OPNsense > System > Gateways)
}

# Backup tunnel on a different relay/provider. Same shape as above; its own
# Mullvad key (device slot), port, interface (wg1) and gateways. Gateway
# groups (A tier 1, B tier 2, no WAN) are created in the UI.
resource "opnsense_wireguard_client" "mullvad_peer_b" {
  name           = "mullvad-server-b"
  enabled        = true
  public_key     = data.vault_kv_secret_v2.mullvad_b.data["server_pubkey"]
  tunnel_address = ["0.0.0.0/0", "::/0"]
  server_address = data.vault_kv_secret_v2.mullvad_b.data["server"]
  server_port    = 51820
  keep_alive     = 25
}

resource "opnsense_wireguard_server" "mullvad_b" {
  name           = "mullvad-b"
  enabled        = true
  private_key    = data.vault_kv_secret_v2.mullvad_b.data["private_key"]
  public_key     = data.vault_kv_secret_v2.mullvad_b.data["public_key"]
  tunnel_address = [for a in split(",", data.vault_kv_secret_v2.mullvad_b.data["address"]) : replace(trimspace(a), "/128", "/127")]
  peers          = [opnsense_wireguard_client.mullvad_peer_b.id]
  port           = 51821
  mtu            = 1420
  disable_routes = true
  gateway        = "10.74.127.54" # Arbitrary unique next hop (tunnel IP - 1); Mullvad_B_VPNV4
}

# =============================================================================
# Firewall Aliases
# =============================================================================
# Aliases are named groups of IPs, networks, or ports that can be referenced
# in firewall rules. They make rules more readable and easier to maintain.

# Google DNS servers - blocked to force devices to use local DNS (AdGuard)
# Chromecast and Android TV are hardcoded to use these, ignoring DHCP DNS
resource "opnsense_firewall_alias" "google_dns" {
  name        = "Google_DNS"
  type        = "host"
  description = "Google DNS servers (blocked to enforce local DNS)"
  content     = ["8.8.8.8", "8.8.4.4"]
}

# RFC1918 private network ranges - useful for blocking inbound from WAN
resource "opnsense_firewall_alias" "rfc1918" {
  name        = "rfc1918"
  type        = "network"
  description = "Private network ranges (RFC1918)"
  content     = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]
}

# LAN network alias - references your local subnet
resource "opnsense_firewall_alias" "lan_network" {
  name        = "lan_network"
  type        = "network"
  description = "Local LAN subnet"
  content     = [var.lan_subnet]
}

# VPN exempt devices - these bypass the VPN and use WAN directly
resource "opnsense_firewall_alias" "vpn_exempt_devices" {
  name        = "VPN_Exempt"
  type        = "host"
  description = "Devices that bypass VPN and use WAN directly"
  content = [
    "192.168.1.10", # chromecast WiFi (needs direct WAN for Private DNS bootstrap)
    "192.168.1.11", # chromecast Ethernet
    "192.168.1.25", # frodo (Home Assistant - cloud integrations require non-VPN)
    "192.168.1.50", # ammars-pc
    "192.168.1.51", # phone
  ]
}

# Same devices by MAC, so their changing IPv6 addresses stay exempt too
resource "opnsense_firewall_alias" "vpn_exempt_devices_mac" {
  name        = "VPN_Exempt_MAC"
  type        = "mac"
  description = "VPN exempt devices by MAC (resolves IPv4 and IPv6)"
  content = [
    local.mac_addresses.chromecast,
    local.mac_addresses.chromecast_eth,
    local.mac_addresses.frodo,
    local.mac_addresses.ammars_pc,
    local.mac_addresses.phone,
  ]
}

# IPv6 destinations that must not go through the VPN (LAN prefix is dynamic, so use the LAN net alias)
resource "opnsense_firewall_alias" "local_v6" {
  name        = "local_v6"
  type        = "network"
  description = "Local IPv6 destinations (LAN prefix, ULA, link-local, multicast)"
  content     = ["__lan_network", "fc00::/7", "fe80::/10", "ff00::/8"]
}

# Everything that never leaves the local network (both families); used by the VPN backstop
resource "opnsense_firewall_alias" "local_any" {
  name        = "local_any"
  type        = "network"
  description = "Local destinations: RFC1918, link-local, multicast, broadcast, local IPv6"
  content = [
    opnsense_firewall_alias.rfc1918.name,
    "169.254.0.0/16",
    "224.0.0.0/4",
    "255.255.255.255/32",
    opnsense_firewall_alias.local_v6.name,
  ]
}

# VPN exempt destinations - these endpoints bypass VPN for all devices
resource "opnsense_firewall_alias" "vpn_exempt_destinations" {
  name        = "VPN_Exempt_Dest"
  type        = "host"
  description = "Destinations that bypass VPN (WAF blocks Mullvad IPs)"
  content = [
    "api.deepseek.com",
    "api.kimi.com",
    "api.tavily.com",
    "code.forgejo.org",
    # Game stores — VPN IPs trigger CAPTCHA/account-lock on login
    "www.epicgames.com",
    "epicgames.com",
    "gaming.amazon.com",
    "www.amazon.com",
    "www.gog.com",
    "store.steampowered.com",
    "steamcommunity.com",
  ]
}

# =============================================================================
# Firewall Rules
# =============================================================================
# Rules are processed in order. The 'sequence' field determines priority
# (lower numbers = higher priority, processed first).

# Block Google DNS - forces Chromecast/Android TV to use DHCP-provided DNS (AdGuard)
# These devices are hardcoded to use 8.8.8.8/8.8.4.4, ignoring manual DNS settings
resource "opnsense_firewall_filter" "block_google_dns_udp" {
  enabled     = false # TEMPORARILY DISABLED - breaking cluster DNS
  sequence    = 2
  description = "Block Google DNS UDP (force local DNS)"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action    = "block"
    direction = "in"
    protocol  = "UDP"

    destination = {
      net  = opnsense_firewall_alias.google_dns.name
      port = "53"
    }
  }
}

resource "opnsense_firewall_filter" "block_google_dns_tcp" {
  enabled     = false # TEMPORARILY DISABLED - breaking cluster DNS
  sequence    = 3
  description = "Block Google DNS TCP (force local DNS)"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action    = "block"
    direction = "in"
    protocol  = "TCP"

    destination = {
      net  = opnsense_firewall_alias.google_dns.name
      port = "53"
    }
  }
}

# Anti-lockout rule: Always allow access to the router's web interface
# This prevents you from accidentally locking yourself out
resource "opnsense_firewall_filter" "anti_lockout" {
  enabled     = true
  sequence    = 1
  description = "Anti-lockout: Allow LAN access to router HTTPS"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action    = "pass"
    direction = "in"
    protocol  = "TCP"

    destination = {
      net  = "(self)"
      port = "443"
    }
  }
}

# Work VLAN access control (LAN side)
# Order: SSH (4), Comin metrics (5), blanket block (6). These must stay ahead
# of lan_to_lan (7), vpn_exempt_destinations (8) and vpn_exempt_lan (9) or
# LAN hosts reach 10.30.30.0/24.

# Allow SSH from the two admin hosts to the work VM. No gateway = direct
# routing to the locally-attached Work VLAN (never WAN/Mullvad).
resource "opnsense_firewall_filter" "lan_ssh_to_work" {
  count       = var.work_vlan_interface_configured ? 1 : 0
  enabled     = true
  sequence    = 4
  description = "Allow admin hosts SSH to Denethor"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action    = "pass"
    direction = "in"
    protocol  = "TCP"

    source = {
      net = opnsense_firewall_alias.work_admin_hosts[0].name
    }

    destination = {
      net  = opnsense_firewall_alias.denethor_host[0].name
      port = "22"
    }
  }
}

# Narrow metrics pinhole: only k3s Prometheus scrapers → Denethor :4243.
# Stays ahead of the blanket LAN→Work block below.
resource "opnsense_firewall_filter" "lan_comin_metrics_to_work" {
  count       = var.work_vlan_interface_configured ? 1 : 0
  enabled     = true
  sequence    = 5
  description = "Allow k3s scrapers Comin metrics to Denethor"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action    = "pass"
    direction = "in"
    protocol  = "TCP"

    source = {
      net = opnsense_firewall_alias.prometheus_scrapers[0].name
    }

    destination = {
      net  = opnsense_firewall_alias.denethor_host[0].name
      port = "4243"
    }
  }
}

# Everything else on the LAN is blocked from the Work VLAN
resource "opnsense_firewall_filter" "lan_block_work" {
  count       = var.work_vlan_interface_configured ? 1 : 0
  enabled     = true
  sequence    = 6
  description = "Block LAN to Work VLAN"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action    = "block"
    direction = "in"
    protocol  = "any"

    destination = {
      net = opnsense_firewall_alias.work_network[0].name
    }
  }
}

# VPN-exempt destinations bypass VPN (for services that block Mullvad IPs).
# Sequence 8: after the Work block (6) and lan_to_lan (7), so local traffic
# from exempt devices is never forced out the WAN gateway.
resource "opnsense_firewall_filter" "vpn_exempt_destinations" {
  count       = var.vpn_gateway_configured ? 1 : 0
  enabled     = true
  sequence    = 8
  description = "VPN exempt: Route to specific destinations via WAN"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action    = "pass"
    direction = "in"
    protocol  = "TCP"

    destination = {
      net  = opnsense_firewall_alias.vpn_exempt_destinations.name
      port = "443"
    }
  }

  source_routing = {
    gateway = var.wan_gateway_name
  }
}

# VPN-exempt devices bypass VPN and use WAN directly
resource "opnsense_firewall_filter" "vpn_exempt_lan" {
  count       = var.vpn_gateway_configured ? 1 : 0
  enabled     = true
  sequence    = 9
  description = "VPN exempt: LAN devices bypass VPN"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action    = "pass"
    direction = "in"
    protocol  = "any"

    source = {
      net = opnsense_firewall_alias.vpn_exempt_devices.name
    }
  }

  source_routing = {
    gateway = var.wan_gateway_name
  }
}

# Block IPv6 DNS to force Chromecast to use IPv4 DNS (which gets NAT redirected to AdGuard)
resource "opnsense_firewall_filter" "block_ipv6_dns_udp" {
  enabled     = true
  sequence    = 10
  description = "Block IPv6 DNS UDP (force IPv4 DNS for Chromecast)"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action      = "block"
    direction   = "in"
    ip_protocol = "inet6"
    protocol    = "UDP"

    destination = {
      port = "53"
    }
  }
}

resource "opnsense_firewall_filter" "block_ipv6_dns_tcp" {
  enabled     = true
  sequence    = 11
  description = "Block IPv6 DNS TCP (force IPv4 DNS for Chromecast)"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action      = "block"
    direction   = "in"
    ip_protocol = "inet6"
    protocol    = "TCP"

    destination = {
      port = "53"
    }
  }
}

# Allow LAN-to-LAN traffic without VPN (local services must be reachable)
resource "opnsense_firewall_filter" "lan_to_lan" {
  count       = var.vpn_gateway_configured ? 1 : 0
  enabled     = true
  sequence    = 7
  description = "Allow LAN to local destinations (no VPN)"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action    = "pass"
    direction = "in"
    protocol  = "any"

    destination = {
      net = opnsense_firewall_alias.rfc1918.name
    }
  }

  # No gateway = direct routing, bypasses VPN
}

# Allow all outbound traffic from LAN
# When VPN gateway is configured, routes through Mullvad VPN
resource "opnsense_firewall_filter" "lan_to_any" {
  enabled     = true
  sequence    = 12
  description = var.vpn_gateway_configured ? "Allow LAN to any destination (via VPN)" : "Allow LAN to any destination"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action    = "pass"
    direction = "in"
    protocol  = "any"
  }

  source_routing = {
    gateway = var.vpn_gateway_configured ? var.vpn_gateway_name : ""
  }

  internal_tagging = {
    set_local = var.vpn_gateway_configured ? local.vpn_kill_switch_tag : ""
  }
}

# -----------------------------------------------------------------------------
# LAN IPv6: local first (so exempt devices keep local routing), exemptions, then VPN
# -----------------------------------------------------------------------------

resource "opnsense_firewall_filter" "vpn_exempt_destinations_v6" {
  count       = var.vpn_gateway_configured ? 1 : 0
  enabled     = true
  sequence    = 14
  description = "VPN exempt IPv6: Route to specific destinations via WAN"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action      = "pass"
    direction   = "in"
    ip_protocol = "inet6"
    protocol    = "TCP"

    destination = {
      net  = opnsense_firewall_alias.vpn_exempt_destinations.name
      port = "443"
    }
  }

  source_routing = {
    gateway = var.wan6_gateway_name
  }
}

resource "opnsense_firewall_filter" "vpn_exempt_lan_v6" {
  count       = var.vpn_gateway_configured ? 1 : 0
  enabled     = true
  sequence    = 15
  description = "VPN exempt IPv6: LAN devices bypass VPN"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action      = "pass"
    direction   = "in"
    ip_protocol = "inet6"
    protocol    = "any"

    source = {
      net = opnsense_firewall_alias.vpn_exempt_devices_mac.name
    }
  }

  source_routing = {
    gateway = var.wan6_gateway_name
  }
}

resource "opnsense_firewall_filter" "lan_to_local_v6" {
  count       = var.vpn_gateway_configured ? 1 : 0
  enabled     = true
  sequence    = 13
  description = "Allow LAN IPv6 to local destinations (no VPN)"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action      = "pass"
    direction   = "in"
    ip_protocol = "inet6"
    protocol    = "any"

    destination = {
      net = opnsense_firewall_alias.local_v6.name
    }
  }
}

resource "opnsense_firewall_filter" "lan_to_any_v6" {
  count       = var.vpn_gateway_configured ? 1 : 0
  enabled     = true
  sequence    = 16
  description = "Allow LAN IPv6 to any destination (via VPN)"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action      = "pass"
    direction   = "in"
    ip_protocol = "inet6"
    protocol    = "any"
  }

  source_routing = {
    gateway = var.vpn6_gateway_name
  }

  internal_tagging = {
    set_local = local.vpn_kill_switch_tag
  }
}

# Backstop: if a VPN rule above is skipped (gateway down + "skip rules"), its
# traffic is never tagged and would fall through to the default allow rules.
# Drop anything non-local that got this far. Normally nothing reaches it.
resource "opnsense_firewall_filter" "lan_vpn_backstop" {
  count       = var.vpn_gateway_configured ? 1 : 0
  enabled     = true
  sequence    = 18
  description = "VPN backstop: block LAN internet if VPN rule skipped"

  interface = {
    interface = ["lan"]
  }

  filter = {
    action      = "block"
    direction   = "in"
    ip_protocol = "inet46"
    protocol    = "any"
    log         = true

    destination = {
      net    = opnsense_firewall_alias.local_any.name
      invert = true
    }
  }
}

# Kill switch: VPN-routed traffic is tagged above; if it ever reaches WAN
# (gateway down, rule skipped, misconfig), drop it instead of leaking.
resource "opnsense_firewall_filter" "vpn_kill_switch" {
  count       = var.vpn_gateway_configured ? 1 : 0
  enabled     = true
  sequence    = 17
  description = "VPN kill switch: block tagged traffic leaving via WAN"

  interface = {
    interface = ["wan"]
  }

  filter = {
    action      = "block"
    direction   = "out"
    ip_protocol = "inet46"
    protocol    = "any"
    log         = true
  }

  internal_tagging = {
    match_local = local.vpn_kill_switch_tag
  }
}

# =============================================================================
# Kea DHCP Configuration
# =============================================================================
# Kea is the modern DHCP server (successor to ISC DHCP).
# Prerequisites: Enable Kea DHCPv4 in OPNsense UI before applying.

resource "opnsense_kea_subnet" "lan" {
  subnet      = var.lan_subnet
  description = "LAN DHCP subnet"

  pools       = ["192.168.1.100-192.168.1.254"]
  routers     = [var.opnsense_host]
  dns_servers = ["192.168.1.53"] # AdGuard Home (keepalived VIP)
}

resource "opnsense_kea_reservation" "kuwfi_ap" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.2"
  mac_address = local.mac_addresses.kuwfi_ap
  hostname    = "kuwfi-ap"
  description = "KuWFi AX835 Wireless Access Point"
}

resource "opnsense_kea_reservation" "tl_sg108e" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.3"
  mac_address = local.mac_addresses.tl_sg108e
  hostname    = "tl-sg108e"
  description = "TP-Link TL-SG108E Managed Switch"
}

resource "opnsense_kea_reservation" "tl_sg108pe" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.4"
  mac_address = local.mac_addresses.tl_sg108pe
  hostname    = "tl-sg108pe"
  description = "TP-Link TL-SG108PE PoE Switch"
}

resource "opnsense_kea_reservation" "chromecast" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.10"
  mac_address = local.mac_addresses.chromecast
  hostname    = "chromecast"
  description = "Google Chromecast (WiFi)"
}

resource "opnsense_kea_reservation" "chromecast_eth" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.11"
  mac_address = local.mac_addresses.chromecast_eth
  hostname    = "chromecast"
  description = "Google Chromecast (Ethernet)"
}

resource "opnsense_kea_reservation" "gondor" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.20"
  mac_address = local.mac_addresses.gondor
  hostname    = "gondor"
  description = "Proxmox VE Server"
}

resource "opnsense_kea_reservation" "boromir" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.21"
  mac_address = local.mac_addresses.boromir
  hostname    = "boromir"
  description = "NixOS VM (main server)"
}

resource "opnsense_kea_reservation" "ammars_pc" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.50"
  mac_address = local.mac_addresses.ammars_pc
  hostname    = "ammars-pc"
  description = "Desktop PC (VPN exempt)"
}

resource "opnsense_kea_reservation" "framework13" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.63"
  mac_address = local.mac_addresses.framework13
  hostname    = "framework13"
  description = "Framework 13 laptop"
}

resource "opnsense_kea_reservation" "phone" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.51"
  mac_address = local.mac_addresses.phone
  hostname    = "ammars-phone"
  description = "Phone (VPN exempt)"
}

resource "opnsense_kea_reservation" "the_shire" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.23"
  mac_address = local.mac_addresses.the_shire
  hostname    = "the-shire"
  description = "The Shire"
}

resource "opnsense_kea_reservation" "rohan" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.24"
  mac_address = local.mac_addresses.rohan
  hostname    = "rohan"
  description = "Rohan"
}

resource "opnsense_kea_reservation" "frodo" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.25"
  mac_address = local.mac_addresses.frodo
  hostname    = "frodo"
  description = "Home Assistant OS VM"
}

resource "opnsense_kea_reservation" "samwise" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.26"
  mac_address = local.mac_addresses.samwise
  hostname    = "samwise"
  description = "Zigbee2MQTT and MQTT Broker VM"
}

resource "opnsense_kea_reservation" "theoden" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.27"
  mac_address = local.mac_addresses.theoden
  hostname    = "theoden"
  description = "k3s server VM"
}

resource "opnsense_kea_reservation" "aragorn" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.28"
  mac_address = local.mac_addresses.aragorn
  hostname    = "aragorn"
  description = "Devbox / command center VM"
}

resource "opnsense_kea_reservation" "rivendell" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.29"
  mac_address = local.mac_addresses.rivendell
  hostname    = "rivendell"
  description = "HTPC (Trycoo WI6 N100)"
}

resource "opnsense_kea_reservation" "steamdeck" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.110"
  mac_address = local.mac_addresses.steamdeck
  hostname    = "steamdeck"
  description = "Steam Deck (Jovian NixOS)"
}

resource "opnsense_kea_reservation" "steammachine" {
  subnet_id   = opnsense_kea_subnet.lan.id
  ip_address  = "192.168.1.111"
  mac_address = local.mac_addresses.steammachine
  hostname    = "steammachine"
  description = "Steam Machine (Jovian NixOS)"
}

# =============================================================================
# Port Forwarding for Traefik (k8s ingress)
# =============================================================================
# Port forwarding not supported by browningluke/opnsense provider.
#
# MANUAL STEPS REQUIRED in OPNsense UI (Firewall → NAT → Port Forward):
#
# Rule 1 - HTTPS (443):
#   Interface: WAN
#   Protocol: TCP
#   Destination: WAN address, port 443
#   Redirect target IP: 192.168.1.52 (Traefik LoadBalancer)
#   Redirect target port: 443
#   Description: HTTPS to Traefik (k8s ingress)
#
# Rule 2 - HTTP (80) for ACME challenges:
#   Interface: WAN
#   Protocol: TCP
#   Destination: WAN address, port 80
#   Redirect target IP: 192.168.1.52 (Traefik LoadBalancer)
#   Redirect target port: 80
#   Description: HTTP to Traefik (ACME challenges)

# =============================================================================
# DNS Configuration
# =============================================================================
# DNS is handled by AdGuard Home on theoden, boromir, samwise and rivendell, with
# keepalived floating VIP 192.168.1.53. LAN and Guest DHCP hand out the VIP; IoT
# and Work get Quad9 (off-VPN by design). The router itself does not serve DNS:
# its Unbound forwarded over WAN, outside Mullvad, and leaked every lookup.
#
# MANUAL STEPS REQUIRED:
# 1. Disable Unbound: Services → Unbound DNS → Uncheck "Enable". This also stops
#    the router advertising itself as an IPv6 DNS server (RDNSS) on LAN.
# 2. System → Settings → General → DNS servers (the router's own lookups):
#      192.168.1.53 (gateway none), 194.242.2.2 and 9.9.9.9 (gateway WAN_DHCP).
#    The WAN entries let the router resolve Mullvad relay hostnames at boot,
#    before any tunnel is up. Never use 192.168.1.1 here.
#    Uncheck "Allow DNS server list to be overridden by DHCP/PPP on WAN"

# resource "opnsense_kea_reservation" "jellyfin" {
#   subnet_id   = opnsense_kea_subnet.lan.id
#   ip_address  = "192.168.1.11"
#   mac_address = local.mac_addresses.jellyfin
#   hostname    = "jellyfin"
#   description = "Jellyfin homeserver (future)"
# }

# =============================================================================
# VPN Interface Firewall Rules
# =============================================================================
# Allow return traffic on the VPN interface

resource "opnsense_firewall_filter" "vpn_allow_inbound" {
  count       = var.vpn_gateway_configured ? 1 : 0
  enabled     = true
  sequence    = 1
  description = "Allow VPN inbound traffic"

  interface = {
    interface = ["opt3"]
  }

  filter = {
    action    = "pass"
    direction = "in"
    protocol  = "any"
  }
}

# =============================================================================
# Outbound NAT for VPN
# =============================================================================
# NAT rules must be created MANUALLY in OPNsense UI due to a known bug where
# rules created via API fail to load with "no IP address found for opt3".
# See: https://github.com/opnsense/core/issues/2171
#
# Manual NAT rule settings (Firewall → NAT → Outbound → Add):
#   Interface: VPN
#   Source: 192.168.1.0/24 (LAN) or 10.10.10.0/24 (Guest)
#   Translation/target: 10.72.129.112 (Mullvad tunnel IP)
# IPv6 (Firewall → Automation → Source NAT, created via API 2026-12-04):
#   Interface: VPN, IPv6, Source: lan, Translation/target: tunnel IPv6 address
# Backup tunnel: same three rules (LAN v4, Guest v4, LAN v6) on opt5 with tunnel B's
#   addresses ("... to WireGuard VPN B").
#
# resource "opnsense_firewall_nat" "lan_to_vpn" {
#   count       = var.vpn_gateway_configured ? 1 : 0
#   enabled     = true
#   sequence    = 100
#   description = "NAT LAN to WireGuard VPN"
#   interface   = "opt3"
#   protocol    = "any"
#   ip_protocol = "inet"
#
#   source = {
#     net = var.lan_subnet
#   }
#
#   target = {
#     ip = split("/", data.sops_file.secrets.data["mullvad_address"])[0]
#   }
# }
#
# resource "opnsense_firewall_nat" "guest_to_vpn" {
#   count       = var.vpn_gateway_configured ? 1 : 0
#   enabled     = true
#   sequence    = 101
#   description = "NAT Guest to WireGuard VPN"
#   interface   = "opt3"
#   protocol    = "any"
#   ip_protocol = "inet"
#
#   source = {
#     net = var.guest_subnet
#   }
#
#   target = {
#     ip = split("/", data.sops_file.secrets.data["mullvad_address"])[0]
#   }
# }
