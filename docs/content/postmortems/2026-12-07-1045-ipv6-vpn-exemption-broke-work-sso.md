---
date: 2026-12-07
title: Routing LAN IPv6 through Mullvad broke work sign-in for VPN-exempt devices and the Cloudflare tunnel
severity: moderate
duration: ~3 days (2026-12-04 – 2026-12-07)
systems: [opnsense, mullvad, cloudflared, theoden]
tags: [networking, ipv6, vpn, cloudflare-tunnel, sso]
commit: TBD
---

## Summary

The 2026-12-04 hardening sent LAN IPv6 through Mullvad and tried to keep VPN-exempt devices off the VPN with a MAC alias. MAC aliases only learn IPv6 addresses from the router's NDP table, and phones and PCs rotate privacy addresses, so most of an exempt device's IPv6 traffic went through Mullvad anyway. Microsoft sign-in prefers IPv6, saw a Mullvad address, and the work tenant's conditional access blocked it. The same change cut off theoden's Cloudflare tunnel, which was pinned to IPv6 because it already timed out through Mullvad on IPv4. Fixed by making the LAN IPv4-only for internet traffic.

## Timeline

All times CST.

- **2026-12-03 12:07** - Gatus on erebor starts recording failures for the voicemail receiver (served via the Cloudflare tunnel). Cause before 12-04 unknown; journal does not go back that far.
- **2026-12-04 ~13:00** - LAN IPv6 routed through Mullvad, exempt devices matched by `VPN_Exempt_MAC`.
- **2026-12-04 13:53** - cloudflared restarts on theoden and never registers a tunnel connection again (`dial tcp [2606:4700:…]:7844: i/o timeout`).
- **2026-12-07 ~10:20** - Work sites in Edge (split-tunnelled out of the desktop's Mullvad app) show "You cannot access this right now". Same on the phone, except on the IoT Wi-Fi.
- **2026-12-07 ~10:25** - Desktop has 3 global IPv6 addresses; the router's exempt alias knows 1. Outside the desktop's own VPN, IPv4 exits via Spectrum but IPv6 exits via Mullvad.
- **2026-12-07 ~10:35** - LAN IPv6 to the internet rejected; existing IPv6 states cleared. Microsoft sign-in resolves over IPv4 via Spectrum in 0.2s.
- **2026-12-07 ~10:40** - Found the tunnel pinned to IPv6 (`edgeIPVersion = "6"`) and returning 530 from the internet. Its edge port (7844) now goes straight out WAN; 4 tunnel connections register, voicemail `/health` returns 200.

## What Happened

The VPN exemption list was written for IPv4: each exempt device has a DHCP reservation, so its address never changes and a host alias matches it exactly. IPv6 has no such anchor here. Devices pick their own addresses with SLAAC and add new temporary privacy addresses regularly. OPNsense's MAC alias type fills in IP addresses by reading the ARP and NDP tables, so it only knows an address after the device has used it on the LAN, and only after the next alias refresh. Until then that address matches nothing and falls through to the "everything else via Mullvad" rule.

Leak tests on 12-04 all passed, because they checked that protected traffic never leaves via WAN. Nothing checked the reverse: that exempt traffic never goes through the VPN. The failure only showed up when a service that blocks VPN addresses saw one.

The IoT Wi-Fi worked because the IoT VLAN has no IPv6 at all, so every connection used IPv4, which goes straight out WAN.

The Cloudflare tunnel had already been moved to IPv6 in October because its IPv4 edges timed out through Mullvad. That workaround depended on IPv6 going out directly, which the 12-04 change removed. Gatus did alert on the voicemail receiver, but the failures started a day earlier for an unknown reason and the alert ran for days without anyone connecting it to the network change.

## Contributing Factors

- Exempting devices by MAC address is unreliable for IPv6: SLAAC privacy addresses rotate and the alias learns them late.
- Leak tests only proved fail-closed for protected devices, not fail-open for exempt ones.
- Microsoft sign-in prefers IPv6 when available, so the broken path was the one used.
- The cloudflared IPv6 pin was a workaround for Mullvad, recorded only in a code comment, and the 12-04 change didn't check what else used IPv6.
- A long-running Gatus alert for the voicemail receiver blended in.

## What I Was Wrong About

- "A MAC alias exempts a device on both IPv4 and IPv6." It only exempts the addresses the router has already seen.
- "Routing IPv6 through the VPN closes a leak with no downside." It also moved every IPv6-only dependency behind the VPN.
- "If the leak audit is clean, the change is safe." The audit can't see traffic that was wrongly sent *into* the VPN.

## What Helped

- The IoT Wi-Fi gave a quick A/B: no IPv6, no problem.
- `mullvad-exclude curl -4/-6 https://am.i.mullvad.net/connected` showed the split exit in one command.
- Gatus on erebor showed exactly when the tunnel's public endpoint started failing.

## What Could Have Been Worse

- The work tenant's policy threatens password resets for VPN use. Repeated blocked sign-ins from Mullvad addresses could have triggered that.
- Voicemail webhooks were undeliverable for days; missed calls would not have been recorded.

## Is This a Pattern?

- [ ] One-off: Correct and move on
- [x] Pattern: Revisit the approach

Same lesson as 12-04 from the other side: per-device policy needs a stable identity. On IPv4 that's the DHCP reservation. On IPv6 there isn't one without a separate VLAN.

## Action Items

- [x] Reject LAN IPv6 to the internet so clients fall back to IPv4 instantly; local IPv6 still works.
- [x] Send Cloudflare tunnel edge traffic (port 7844) straight out WAN.
- [x] Remove the `VPN_Exempt_MAC` alias and the IPv6 exemption/VPN rules.
- [ ] If IPv6 internet is wanted again, move exempt devices to their own VLAN that egresses WAN, instead of per-address exemptions.
- [ ] Find out why the voicemail receiver check failed on 2026-12-03, before this change.

## Lessons

- Before changing how a protocol family is routed, grep for anything pinned to it (`edgeIPVersion`, `ip -6`, IPv6-only workarounds).
- Test exemptions both ways: protected traffic must never reach WAN, and exempt traffic must never reach the VPN.
- If a site blocks "VPN" only on some networks, compare `curl -4` and `curl -6` exits from that device first.
