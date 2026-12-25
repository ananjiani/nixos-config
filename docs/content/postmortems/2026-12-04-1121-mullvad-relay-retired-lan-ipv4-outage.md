---
date: 2026-12-04
title: Retired Mullvad relay silently black-holed all LAN IPv4, presenting as a DNS outage
severity: major
duration: at least 1h17m (peer down by 09:43 CST, restored 11:00 CST); start not precisely known
systems: [opnsense, wireguard, mullvad, adguard, keepalived, theoden, boromir, samwise, rivendell]
tags: [networking, vpn, wireguard, mullvad, dns, monitoring, ipv6]
commit: TBD
---

## Summary

The OPNsense router's only Mullvad WireGuard peer pointed at `us-dal-wg-001`, a relay Mullvad had retired. The tunnel never handshook, but the policy rule kept sending all non-exempt LAN IPv4 into it. Every AdGuard node lost its IPv4 upstreams, so LAN devices saw "DNS is down". No alert fired.

## Timeline

All times CST.

- **≤08:49** - Prometheus already reports the router WireGuard peer as `stale` (`opnsense_wireguard_peer_status == 3`).
- **09:43** - Peer status drops to `down` (0). From here on, at the latest, LAN IPv4 egress is dead.
- **~10:20** - Router reboots during separate troubleshooting (node-exporter uptime). WAN_DHCP gateway monitoring is edited around this time (4 state changes in 2h). Neither fixes nor causes the tunnel failure.
- **10:35** - Investigation begins. The workstation works because its own Mullvad app bypasses LAN DNS.
- **10:41** - All four AdGuard nodes time out on their upstreams (9.9.9.9, 194.242.2.2) and on any public IPv4. Router DNS (`192.168.1.1`) still resolves.
- **10:42** - IPv6 from the LAN works, but IPv4 doesn't. The problem is IPv4 forwarding, not DNS.
- **~10:50** - The OPNsense API shows the LAN rule routes IPv4 via `Mullvad_VPNV4`. Pf states show `route-to wg0` with `SYN_SENT` and 0 replies. The peer has handshake 0, rx 0, and climbing tx.
- **~10:55** - The configured relay hostname, IPv6 endpoint, and server key are all absent from Mullvad's public relay list. Restarting would re-resolve the same dead endpoint.
- **~10:58** - Peer switched to `us-dal-wg-401`, endpoint and matching server key together. WireGuard reconfigured.
- **11:00** - Verified: fresh handshake, AdGuard on all four nodes returns `NOERROR`, and IPv4 exits via Mullvad.
- **~11:05** - `secret/terraform/mullvad` `server` and `server_pubkey` updated in OpenBao so `tofu apply` will not revert the fix.

## What Happened

The symptom was "devices can't load anything". The router and modem were reachable, so DNS looked like the obvious suspect. AdGuard was running, listening, and holding the VIP. It just couldn't reach any upstream.

Testing from inside the LAN showed the real shape. IPv4 to any public address timed out from every server, IPv6 worked, and the router itself could still resolve names. That pointed at the router's IPv4 forwarding path.

The router's API showed the cause directly. A LAN pass rule sends all non-exempt IPv4 through the `Mullvad_VPNV4` gateway. That gateway has monitoring disabled, so OPNsense reported it "Online" no matter what. The WireGuard peer had never completed a handshake. Its configured relay no longer exists in Mullvad's relay list. WireGuard has no concept of "this server is gone". It kept sending handshake initiations into the void.

The fix needed both a new endpoint and that relay's server public key. Changing only the hostname (or DNS re-resolution) can't work, because every Mullvad relay has its own key.

## Contributing Factors

- **A single pinned relay.** One static WireGuard peer means one relay retirement is a full outage. The Mullvad app hides this by picking from a live list. Raw WireGuard doesn't.
- **The VPN gateway's monitoring is off**, so its status is always "Online". Nothing on the router noticed the tunnel was dead, and there was no failover target anyway.
- **DNS health checks only resolve a local name.** The keepalived check and the blackbox `dns_resolve` probe both query `router.lan`, which AdGuard answers from its own rewrites. They stayed green while public DNS was completely broken.
- **The WireGuard peer metric wasn't alerted on.** `opnsense_wireguard_peer_status` showed `stale`, then `down`, for hours. No rule watched it.
- **Alert delivery depends on the broken path.** Alertmanager's phone-facing webhook posts to ntfy on erebor over the internet. With LAN egress dead, an alert might not have arrived anyway.
- **The symptom pointed at DNS.** The first visible failure was name resolution, which pulled attention toward AdGuard rather than routing.

## What I Was Wrong About

- "The gateway says Online, so the tunnel is up." With monitoring disabled, that status means nothing.
- "Restarting WireGuard will fix a dead tunnel." It re-resolves the same hostname to the same retired endpoint.
- "AdGuard alerts would tell me if DNS broke." They only prove AdGuard answers local names.
- "The router VPN protects my LAN." It only covers IPv4. LAN IPv6 goes straight out via Spectrum, which is also why IPv6 kept working during the outage.

## What Helped

- The OPNsense exporter already exported WireGuard peer status and handshake metrics, which gave the outage start time after the fact.
- The OPNsense API credentials in OpenBao let us read rules, pf states, and WireGuard status without router SSH.
- Mullvad's public relay list made it easy to prove the relay was retired and to get the replacement key.
- The workstation's own Mullvad app kept one machine online for investigation.

## What Could Have Been Worse

- The tempting quick fix was adding servers to `VPN_Exempt`. That would have restored DNS by silently sending traffic out unprotected WAN.
- Loki was returning 502, so router syslog was unavailable. Without the exporter metrics we'd have had no timeline.
- If the outage had started while away from home, nothing would have alerted and nothing would have recovered on its own.

## Follow-up Findings

Hardening the router turned up more problems with the same shape: something quietly working around the VPN, or quietly broken with nobody looking.

- **Router DNS leaked lookups.** OPNsense Unbound forwarded every query over WAN, outside Mullvad. Guest DHCP pointed at it, NixOS hosts listed it as a second nameserver, and the router advertised itself as an IPv6 DNS server (RDNSS) on LAN. On k3s nodes CoreDNS spreads queries across every resolver in `resolv.conf`, so about two of every three cluster lookups went to Unbound, not just fallbacks. Fixed by moving guest DNS to AdGuard (DNS-only firewall opening), IoT to Quad9, NixOS hosts to AdGuard-only resolver lists, and disabling Unbound.
- **Guest and IoT could reach the router's UI and SSH.** Their "allow internet" rules allowed everything not blocked above them, and nothing blocked the router. Now blocked except DHCP.
- **Loki had been down since 2026-10-06.** 14-day retention needed about 20Gi and filled its 20Gi PVC; a zero-byte index file then crash-looped it. `KubePersistentVolumeFillingUp` and `KubePodCrashLooping` fired for two months unnoticed. During repair, scaling the StatefulSet to 0 deleted the PVC (chart default `whenScaled: Delete`) and, through `reclaimPolicy: Delete`, the Longhorn volume and the snapshot taken minutes earlier. All lost data was already past retention, and the daily Longhorn backup to Backblaze still holds a copy from 2026-12-02 (correction: the incident notes originally said no backup existed). Fixed separately: 7-day retention and `enableStatefulSetAutoDeletePVC: false`.
- **Cold-start outage during the final leak test (2026-12-06, ~16:17–16:25 CST).** With Unbound off, both tunnels were disabled to prove fail-closed, then re-enabled. They did not reconnect, so protected devices had no internet for about 8 minutes. Two causes: the peers used relay hostnames, which the router could not resolve because its first resolver (AdGuard) needs a tunnel (`wg syncconf: Name does not resolve`); and toggling the peers off and on left both WireGuard instances with no peer attached. Fixed by switching both peers to the relays' IPv4 addresses (also in `secret/terraform/mullvad{,_b}`) and re-attaching each peer to its instance. The leak test itself passed: nothing protected reached WAN.

## Is This a Pattern?

- [ ] One-off: Correct and move on
- [x] Pattern: Revisit the approach

Single points of failure that report "healthy" regardless of real state. Health checks need to test the thing users rely on (public resolution, real egress), not a proxy for it. Alerts for internet-path failures need to originate outside the LAN.

## Action Items

- [x] Route LAN IPv6 through Mullvad (peer `::/0`, IPv6 gateway, rule, NAT66) and keep exempt hosts exempt via MAC aliases.
- [x] Add a kill switch (`NO_WAN_EGRESS` tag + WAN block) covering IPv4 and IPv6, plus a LAN/guest backstop block in case a VPN rule is skipped. Tested with the peer disabled and with both VPN gateways forced down: protected IPv4 and IPv6 blocked, nothing routed to WAN.
- [x] Put local-destination rules before the VPN-exempt rules (IPv4 and IPv6), so exempt devices' local traffic isn't forced out WAN.
- [x] Add a second Mullvad tunnel on a different relay/provider and a VPN-only gateway group (primary + backup, no WAN member). Enable gateway monitoring on both through the tunnel. Tested: A down → B took over in ~33s; both down → blocked, 0 leaks; restored → back on A.
- [x] Alert when a single tunnel gateway is unhealthy (`MullvadTunnelDown`, warning), so failover is visible. Gateway monitoring is now on, so this reflects the real tunnel.
- [x] Add Gatus checks on erebor that resolve a public name through each AdGuard over Tailscale and notify erebor's ntfy directly.
- [x] Stop router DNS leaking: guest DNS to AdGuard, IoT to Quad9, NixOS hosts AdGuard-only, block guest/IoT from the router.
- [x] Disable Unbound and remove the temporary guest/IoT router DNS rules once the NixOS change is deployed.
- [x] Fix the Loki outage (separate PR: 7-day retention, keep PVC on scale-down).
- [x] Fix the stale `192.168.1.1` "AdGuard upstream" comments.
- [x] Use relay IP addresses for both WireGuard peers so tunnels start without DNS.
- [x] Reboot-test the router: both tunnels, all four gateway monitors, kill switch and DNS must come up unattended. Done 2026-12-25: ~2 min outage, tunnels and monitors up with no manual fixes; a 2-second egress probe through boot saw only Mullvad or no connectivity, never the WAN address; leak audit 0.
- [ ] Fix Longhorn offsite backups: daily backups to Backblaze exist, but since 2026-12-23 most volumes fail with "Failed to get the Snapshot" and `LonghornBackupStale` fires for 12 volumes. A Longhorn snapshot dies with its volume; only the Backblaze copy is a backup.
- [ ] Copy the encrypted router config backups offsite (Backblaze).

## Lessons

- If the LAN loses DNS but the router can still resolve, check IPv4 egress from a LAN host before touching AdGuard.
- A WireGuard peer with handshake 0 and rx 0 is dead regardless of what the gateway page says. Check the endpoint against Mullvad's relay list before restarting anything.
- Replacing a Mullvad relay means changing the endpoint and the server public key together, and updating `secret/terraform/mullvad` so Terraform doesn't undo it.
- After changing what the router uses for DNS, test a cold start. Anything the router must resolve before a tunnel is up (relay hostnames) can't depend on a resolver behind that tunnel.
- If Mullvad renumbers a relay, update `server` in `secret/terraform/mullvad{,_b}`. `MullvadTunnelDown` and failover cover the gap.
- Any resolver that isn't AdGuard is a leak path. Check every place a DNS server gets handed out: DHCP per subnet, IPv6 router advertisements, and each host's own resolver list.
- Before scaling a StatefulSet to 0, check `persistentVolumeClaimRetentionPolicy`. A snapshot on the same volume won't save you.
