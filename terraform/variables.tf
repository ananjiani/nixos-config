variable "domain" {
  description = "Primary domain name"
  type        = string
  default     = "dimensiondoor.xyz"
}

variable "homeserver_ip" {
  description = "Public IP address of the homeserver"
  type        = string
  default     = "70.119.78.245"
}

variable "cloudflare_proxied" {
  description = "Whether to proxy traffic through Cloudflare (orange cloud)"
  type        = bool
  default     = true
}

# OPNsense variables
variable "opnsense_host" {
  description = "OPNsense router IP address or hostname"
  type        = string
  default     = "192.168.1.1"
}

variable "lan_subnet" {
  description = "LAN network CIDR (e.g., 192.168.1.0/24)"
  type        = string
  default     = "192.168.1.0/24"
}

# =============================================================================
# VLAN Configuration
# =============================================================================

variable "vlan_parent_interface" {
  description = "Parent interface for VLANs (e.g., igb1)"
  type        = string
  default     = "igb1"
}

# Guest VLAN (VLAN 10)
variable "guest_vlan_tag" {
  description = "VLAN tag for Guest network"
  type        = number
  default     = 10
}

variable "guest_subnet" {
  description = "Guest network CIDR"
  type        = string
  default     = "10.10.10.0/24"
}

variable "guest_gateway" {
  description = "Guest network gateway IP"
  type        = string
  default     = "10.10.10.1"
}

variable "guest_dhcp_pool" {
  description = "Guest DHCP pool range"
  type        = string
  default     = "10.10.10.100-10.10.10.254"
}

variable "guest_interface" {
  description = "OPNsense interface name for Guest VLAN (set after manual assignment)"
  type        = string
  default     = "opt2"
}

# IoT VLAN (VLAN 20)
variable "iot_vlan_tag" {
  description = "VLAN tag for IoT network"
  type        = number
  default     = 20
}

variable "iot_subnet" {
  description = "IoT network CIDR"
  type        = string
  default     = "10.20.20.0/24"
}

variable "iot_gateway" {
  description = "IoT network gateway IP"
  type        = string
  default     = "10.20.20.1"
}

variable "iot_dhcp_pool" {
  description = "IoT DHCP pool range"
  type        = string
  default     = "10.20.20.100-10.20.20.254"
}

variable "iot_interface" {
  description = "OPNsense interface name for IoT VLAN (set after manual assignment)"
  type        = string
  default     = "opt1"
}

# Work VLAN (VLAN 30) - isolated employer-approved VM (denethor)
variable "work_vlan_tag" {
  description = "VLAN tag for Work network"
  type        = number
  default     = 30
}

variable "work_subnet" {
  description = "Work network CIDR"
  type        = string
  default     = "10.30.30.0/24"
}

variable "work_gateway" {
  description = "Work network gateway IP"
  type        = string
  default     = "10.30.30.1"
}

variable "work_dhcp_pool" {
  description = "Work DHCP pool range"
  type        = string
  default     = "10.30.30.100-10.30.30.254"
}

variable "work_interface" {
  description = "OPNsense interface name for Work VLAN (set after manual assignment)"
  type        = string
  default     = "opt4"
}

# Deployment control - set to true after manually configuring VLAN interfaces in OPNsense UI
variable "vlan_interfaces_configured" {
  description = "Set to true after manually assigning VLAN interfaces in OPNsense UI"
  type        = bool
  default     = true
}

# Separate from vlan_interfaces_configured: the Work VLAN still needs manual
# interface assignment (opt4 @ 10.30.30.1/24) and a Kea active-interface entry.
variable "work_vlan_interface_configured" {
  description = "Set to true after manually assigning the Work VLAN interface in OPNsense UI and adding it to Kea active interfaces"
  type        = bool
  default     = true
}

# =============================================================================
# WireGuard VPN (Mullvad)
# =============================================================================
# Mullvad credentials are loaded from SOPS secrets:
#   - mullvad_private_key
#   - mullvad_public_key
#   - mullvad_address
#   - mullvad_server
#   - mullvad_server_pubkey

variable "vpn_gateway_configured" {
  description = "Set to true after manually creating VPN gateway in OPNsense UI"
  type        = bool
  default     = true
}

variable "vpn_gateway_name" {
  description = "IPv4 VPN gateway group in OPNsense (Mullvad A tier 1, B tier 2, no WAN; created in UI)"
  type        = string
  default     = "Mullvad_Failover_V4"
}

variable "wan_gateway_name" {
  description = "Name of the WAN gateway in OPNsense"
  type        = string
  default     = "WAN_DHCP"
}

variable "wan6_gateway_name" {
  description = "Name of the IPv6 WAN gateway in OPNsense"
  type        = string
  default     = "WAN_DHCP6"
}

variable "vpn6_gateway_name" {
  description = "IPv6 VPN gateway group in OPNsense (Mullvad A tier 1, B tier 2, no WAN; created in UI)"
  type        = string
  default     = "Mullvad_Failover_V6"
}

# =============================================================================
# Proxmox Configuration
# =============================================================================

variable "proxmox_host" {
  description = "Proxmox VE host IP address or hostname"
  type        = string
  default     = "192.168.1.20"
}

variable "proxmox_node" {
  description = "Proxmox node name"
  type        = string
  default     = "gondor"
}

variable "proxmox_datastore" {
  description = "Default datastore for VM disks"
  type        = string
  default     = "local-lvm"
}

# =============================================================================
# OpenBao Configuration
# =============================================================================

variable "openbao_address" {
  description = "OpenBao server address (via Tailscale on erebor)"
  type        = string
  default     = "http://100.64.0.21:8200"
}

# =============================================================================
# AWS Configuration (KMS auto-unseal)
# =============================================================================

variable "aws_region" {
  description = "AWS region for KMS auto-unseal key"
  type        = string
  default     = "eu-central-1" # Frankfurt (closest to Hetzner Falkenstein)
}

# =============================================================================
# Hetzner Cloud Configuration
# =============================================================================

variable "hetzner_server_type" {
  description = "Hetzner server type for erebor VPS"
  type        = string
  default     = "cx23" # 2 vCPU, 4GB RAM, 40GB disk (~EUR 4/month)
}

variable "hetzner_location" {
  description = "Hetzner datacenter location"
  type        = string
  default     = "fsn1" # Falkenstein, Germany (eu-central)
}

variable "ssh_public_key_path" {
  description = "Path to SSH public key file"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}
