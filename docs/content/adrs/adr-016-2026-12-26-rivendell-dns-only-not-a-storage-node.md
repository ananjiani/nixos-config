---
date: 2026-12-26
title: Rivendell stays a DNS host, not a Kubernetes workload or storage node
status: accepted
supersedes:
superseded_by:
systems: [rivendell, k3s, longhorn, adguard]
tags: [kubernetes, longhorn, hardware, power, reliability]
---

## Context and Problem Statement

Rivendell is a bare-metal mini PC (Intel N100, Realtek r8169 NIC) and the only cluster node that is not a Proxmox VM on the UPS. It runs AdGuard (keepalived priority 70, last DNS fallback) and joined k3s as an agent. It repeatedly loses power with no clean shutdown: SMART counts 48 unsafe power-offs out of 54 power cycles, and the house UPS saw no outage on those dates, so the cause is local (outlet, brick, barrel jack, or cabling being disturbed). After a cut it stays off until someone presses the button. In August it was off for 12 days; Longhorn was left with 10 of 18 volumes degraded.

It was cordoned and removed from Longhorn replica scheduling on 2026-08-15 "until its outage is understood". A 48-hour probation workload failed on 2026-08-20 (container killed, exit 137) and passed on a later re-run, but no decision was recorded, so it sat half-in: cordoned and holding no replicas, yet still running longhorn-manager. In December its instance-manager broke and, because backup work was still assigned to it, most nightly offsite backups stalled from 2026-12-23.

## Decision Drivers

- Storage and scheduling must survive a node vanishing for days without manual work.
- The power problem is local and may recur whenever cables near it are touched; it has no UPS.
- Offsite backups must not depend on the least reliable node.
- Single operator: a half-decided state gets forgotten (this one lasted four months).

## Considered Options

1. Keep rivendell for DNS only; run no Kubernetes workloads or Longhorn components on it.
2. Put it on the UPS, set BIOS "Restore on AC Power Loss" to Power On, and return it to full service after a long clean soak.
3. Remove it from the cluster entirely (or power it off).

## Decision Outcome

Chosen option: 1, DNS only, because it removes rivendell from every path where a sudden power-off causes damage (Longhorn manager, replicas, backup ownership, scheduled pods) while keeping its useful role as the fourth AdGuard node.

- k3s node stays cordoned; `NodeCordonedTooLong` excludes it.
- `longhornManager.nodeSelector` pins longhorn-manager to `node-role.kubernetes.io/control-plane=true` (the three VMs), so no instance-manager or backup ownership lands on rivendell. Once its Longhorn node reports `Ready=False` (`ManagerPodMissing`), the node object is deleted as cleanup. Engine-image and CSI plugin DaemonSet pods still run there; they hold no data.
- The probation workload is removed.

### Consequences

- Good: backups and volume health no longer depend on rivendell's power.
- Good: the cordon is documented instead of looking like a forgotten maintenance step.
- Bad: three Longhorn nodes only; `defaultReplicaCount: 3` leaves no spare node for rebuilds.
- Bad: rivendell's CPU/RAM sit idle for Kubernetes.
- Neutral: DaemonSets (metallb, alloy, Longhorn engine-image and CSI plugin) still run there; they hold no state.
- Neutral: AdGuard on rivendell is still the last DNS fallback and still has no UPS.

### Confirmation

- `kubectl -n longhorn-system get pods -o wide` shows no longhorn-manager or instance-manager on rivendell.
- A new nightly backup completes for every volume and `LonghornBackupStale` clears. Backup requests stuck on rivendell are cleaned up only after checking they failed; deleting a Backup CR also deletes that backup in S3 unless it carries `longhorn.io/delete-custom-resource-only`.
- SMART "Unsafe Shutdowns" on rivendell (48 on 2026-12-26) is the cheap check for further power loss.

## Pros and Cons of the Options

### 1. DNS only

- Good: smallest change; fixes the backup stall immediately.
- Good: easy to reverse later (drop the nodeSelector, uncordon).
- Bad: wastes the node's capacity.

### 2. UPS and return to service

- Good: restores a fourth storage/workload node.
- Good: BIOS auto power-on would turn multi-day outages into minutes.
- Bad: needs physical work and a long soak to trust it; the August probation failure was never explained.
- Neutral: worth revisiting if rivendell gets a UPS outlet; supersede this ADR then.

### 3. Remove from the cluster

- Good: simplest mental model.
- Bad: if it means powering the host off, it loses the fourth AdGuard node. Removing only its k3s membership would keep AdGuard (a host service) but drop the metrics/log agents for little gain.
