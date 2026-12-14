# ammars-pc — Primary desktop workstation
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:

let
  autoDeployRevision = inputs.self.rev or "";
  # Dedicated Sunshine stream output (DP-3). The EDID advertises 10-bit
  # DisplayPort, BT.2020, and PQ HDR with Steam Deck OLED luminance metadata.
  sunshineEdidName = "sunshine-hdr";
  sunshineEdid =
    pkgs.runCommand "sunshine-hdr-edid"
      {
        nativeBuildInputs = [ pkgs.edid-decode ];
        compressFirmware = false;
      }
      ''
        mkdir -p "$out/lib/firmware/edid"
        printf '%s' \
          'AP///////wAx2AAAAAAAAAUWAQS1IRR4Al7ApFlKmCUgUFQgAACBAAEBAQEBAQEBAQEBAQEBRTMAwFEgLTBYiDYATdAQAAAcAAAA/wBMaW51eCAjMAogICAgAAAAEAAAAAAAAAAAAAAAAAAAAAAA/ABzdW4xMjgweDgwMAogAQsCAxKA4gDK4wXAIOYGBQGKcwIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABA==' \
          | base64 --decode > "$out/lib/firmware/edid/${sunshineEdidName}.bin"
        edid-decode --check "$out/lib/firmware/edid/${sunshineEdidName}.bin"
      '';

  mkSunshineOutput =
    {
      name,
      mode,
      hdr ? false,
    }:
    pkgs.writeText "niri-sunshine-${name}.kdl" ''
      output "DP-3" {
          ${lib.optionalString hdr ''
            hdr mode="on" {
                reference-luminance 203
            }
          ''}
          scale 1
          transform "normal"
          mode custom=true "${mode}"
      }
    '';
  # Plan 2026-08-19 Phase 10 — shared activity gate for store maintenance.
  # Allows maintenance when Niri is absent (session over / powered off) or
  # swaylock holds the lock; exit 1 from ExecCondition makes systemd SKIP
  # (not fail) the unit. The niri-hdr fork keeps the `niri` binary name and
  # swaylock-effects keeps `swaylock`; matches the Aragorn deploy gate.
  nixMaintenanceGate = pkgs.writeShellScript "nix-maintenance-gate" ''
    if ${pkgs.procps}/bin/pgrep -u ammar -x niri >/dev/null 2>&1 \
      && ! ${pkgs.procps}/bin/pgrep -u ammar -x swaylock >/dev/null 2>&1; then
      echo "nix maintenance skipped: Niri session is active and unlocked" >&2
      exit 1
    fi
  '';

  # Plan 2026-08-19 Phase 9/10 — target-side TOCTOU guard. Aragorn's
  # controller drops a root-owned /run/ammars-pc-auto-deploy marker holding
  # the exact SHA immediately before `deploy` and removes it on exit. This
  # guard is a no-op when the marker is absent, so manual `nh os switch` /
  # `nh home switch` are never affected. When present, every condition must
  # hold or activation fails closed (deploy-rs rolls back): valid SHA, session
  # locked or absent, store maintenance inactive, checkout clean / on main /
  # HEAD exactly the marker SHA. Runs both from the NixOS activation script
  # (as root) and the Home Manager activation (as ammar).
  ammarsPcAutoDeployGuard = pkgs.writeShellApplication {
    name = "ammars-pc-auto-deploy-guard";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.gnugrep
      pkgs.procps
      pkgs.systemd
      pkgs.util-linux
    ];
    text = ''
      set -euo pipefail
      marker=/run/ammars-pc-auto-deploy
      [ -f "$marker" ] || exit 0

      fail() {
        echo "ammars-pc-auto-deploy-guard: $1" >&2
        exit 1
      }

      sha="$(cat "$marker")"
      printf '%s' "$sha" | grep -qxE '[0-9a-f]{40}' || fail "invalid marker sha: $sha"

      # A rollback activates an older generation while the new generation's
      # marker still exists. Only guard the exact generation requested by the
      # controller; old generations must remain free to roll back.
      expected_sha=${lib.escapeShellArg autoDeployRevision}
      if [ "$sha" != "$expected_sha" ]; then
        echo "ammars-pc-auto-deploy-guard: marker targets $sha; this generation is $expected_sha, skipping" >&2
        exit 0
      fi

      # NixOS activation runs as root; Home Manager activation runs as ammar.
      # git must run as the repo owner to avoid dubious-ownership failures.
      if [ "$(id -u)" -eq 0 ]; then
        as_ammar=(runuser -u ammar --)
      else
        as_ammar=()
      fi

      # The niri-hdr fork keeps the upstream `niri` binary name.
      if pgrep -u ammar -x niri >/dev/null 2>&1 \
        && ! pgrep -u ammar -x swaylock >/dev/null 2>&1; then
        fail "Niri session is active and unlocked"
      fi

      for unit in nix-optimise.service nix-gc.service; do
        if systemctl is-active --quiet "$unit"; then
          fail "$unit is active"
        fi
      done

      repo=/home/ammar/.dotfiles
      [ -d "$repo/.git" ] || fail "missing $repo/.git"

      # Submodules (doom-emacs) are edit-only checkouts; Nix builds from flake inputs.
      status="$("''${as_ammar[@]}" git -C "$repo" status --porcelain --untracked-files=all --ignore-submodules=all)" \
        || fail "git status failed"
      [ -z "$status" ] || fail "checkout is dirty"

      branch="$("''${as_ammar[@]}" git -C "$repo" rev-parse --abbrev-ref HEAD)" \
        || fail "git rev-parse failed"
      [ "$branch" = main ] || fail "branch is $branch, not main"

      head="$("''${as_ammar[@]}" git -C "$repo" rev-parse HEAD)" \
        || fail "git rev-parse failed"
      [ "$head" = "$sha" ] || fail "HEAD $head != deployed $sha"
    '';
  };

  sunshineDeckSdr = mkSunshineOutput {
    name = "deck-sdr";
    mode = "1280x800@90";
  };
  sunshineDeckHdr = mkSunshineOutput {
    name = "deck-hdr";
    mode = "1280x800@90";
    hdr = true;
  };
  sunshineThorSdr = mkSunshineOutput {
    name = "thor-sdr";
    mode = "1920x1080@120";
  };

  # Lease CoreCtrl's manual Gaming profile across Sunshine + GameMode so one
  # client does not deactivate while the other still needs it.
  corectrlLeaseHelper = pkgs.writeShellScript "corectrl-gaming-lease" ''
    set -euo pipefail
    corectrl=${lib.getExe' pkgs.corectrl "corectrl"}
    pgrep=${lib.getExe' pkgs.procps "pgrep"}
    sleep=${lib.getExe' pkgs.coreutils "sleep"}
    timeout=${lib.getExe' pkgs.coreutils "timeout"}
    systemd_run=${lib.getExe' pkgs.systemd "systemd-run"}
    mkdir=${lib.getExe' pkgs.coreutils "mkdir"}
    rm=${lib.getExe' pkgs.coreutils "rm"}
    touch=${lib.getExe' pkgs.coreutils "touch"}
    flock=${lib.getExe' pkgs.util-linux "flock"}
    find=${lib.getExe' pkgs.findutils "find"}

    state_dir="''${XDG_RUNTIME_DIR:?}/corectrl-gaming-leases"
    lock_file="''${XDG_RUNTIME_DIR}/corectrl-gaming-leases.lock"
    socket_path="''${TMPDIR:-/tmp}/CoreCtrl"

    usage() {
      echo "usage: $0 acquire|release sunshine|gamemode" >&2
      exit 1
    }

    corectrl_running() {
      "$pgrep" --uid "$UID" -f '(^|/)corectrl( |$)' >/dev/null
    }

    [ "$#" -eq 2 ] || usage
    action=$1
    owner=$2
    case "$action" in
      acquire | release) ;;
      *) usage ;;
    esac
    case "$owner" in
      sunshine | gamemode) ;;
      *) usage ;;
    esac

    "$mkdir" -p "$state_dir"
    exec 9>"$lock_file"
    "$flock" -w 5 9

    case "$action" in
      acquire)
        if ! corectrl_running; then
          "$rm" -f "$socket_path"
          "$systemd_run" --user --unit=corectrl-lease --collect --property=Type=exec -- \
            "$corectrl" --minimize-systray
        fi
        for _ in {1..20}; do
          if corectrl_running && [ -S "$socket_path" ]; then
            break
          fi
          "$sleep" 0.5
        done
        corectrl_running
        [ -S "$socket_path" ]
        "$timeout" 5 "$corectrl" --activate-manual-profile Gaming
        "$touch" "$state_dir/$owner"
        ;;
      release)
        if [ ! -e "$state_dir/$owner" ]; then
          exit 0
        fi
        "$rm" -f "$state_dir/$owner"
        if [ -z "$("$find" "$state_dir" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
          if corectrl_running && [ -S "$socket_path" ]; then
            "$timeout" 5 "$corectrl" --deactivate-manual-profile Gaming
          fi
        fi
        ;;
    esac
  '';

  # Sunshine provides client mode and HDR state to prep commands. Installing
  # the matching first-priority niri fragment switches DP-3 atomically; restore
  # removes it so the static Home Manager DP-3 `off` block takes over again.
  sunshineDisplayHelper = pkgs.writeShellScript "sunshine-niri-display" ''
    set -euo pipefail
    niri=${lib.getExe config.programs.niri.package}
    jq=${lib.getExe pkgs.jq}
    install=${lib.getExe' pkgs.coreutils "install"}
    rm=${lib.getExe' pkgs.coreutils "rm"}
    lease=${corectrlLeaseHelper}
    fragment_path="''${XDG_CONFIG_HOME:-$HOME/.config}/niri/sunshine.kdl"

    setup() {
      mode="''${SUNSHINE_CLIENT_WIDTH:-1280}x''${SUNSHINE_CLIENT_HEIGHT:-800}@''${SUNSHINE_CLIENT_FPS:-90}"
      hdr="''${SUNSHINE_CLIENT_HDR:-false}"
      case "$mode:$hdr" in
        1280x800@90:false) fragment=${sunshineDeckSdr} ;;
        1280x800@90:true) fragment=${sunshineDeckHdr} ;;
        1920x1080@120:false) fragment=${sunshineThorSdr} ;;
        *)
          echo "unsupported Sunshine display profile: $mode HDR=$hdr" >&2
          return 1
          ;;
      esac

      "$install" -Dm0644 "$fragment" "$fragment_path" &&
        "$niri" msg action load-config-file &&
        "$niri" msg output DP-3 on &&
        "$niri" msg action move-workspace-to-monitor --reference "gaming" DP-3 &&
        "$niri" msg action focus-workspace "gaming"

      steam_id=$("$niri" msg -j windows | "$jq" -r 'first(.[] | select(.app_id == "steam") | .id)')
      "$niri" msg action focus-window --id "$steam_id"
      "$niri" msg action expand-column-to-available-width

      "$lease" acquire sunshine
    }

    restore() {
      failed=0
      "$lease" release sunshine || failed=1
      "$niri" msg action move-workspace-to-monitor --reference "gaming" "Samsung Electric Company Odyssey G93SC HNTW800771" || failed=1
      "$rm" -f "$fragment_path" || failed=1
      "$niri" msg action load-config-file || failed=1
      "$niri" msg output DP-3 off || failed=1
      return "$failed"
    }

    case "''${1:-}" in
      setup)
        if ! setup; then
          restore || true
          exit 1
        fi
        ;;
      restore)
        restore
        ;;
      *)
        echo "usage: $0 setup|restore" >&2
        exit 1
        ;;
    esac
  '';
in
{
  imports = [
    ./hardware-configuration.nix
    ../_profiles/workstation/configuration.nix
    ./samba.nix
    ../../modules/nixos/amd.nix
    ../../modules/nixos/bluetooth.nix
    ../../modules/nixos/android.nix
    ../../modules/nixos/nfs-client.nix
    ../../modules/nixos/openconnect.nix
    ../../modules/nixos/networking.nix
    ../../modules/nixos/tailscale.nix
  ];

  # Desktop uses age key from home directory (servers use /var/lib/sops-nix/)
  sops.age.keyFile = "/home/ammar/.config/sops/age/keys.txt";

  # Custom modules configuration
  modules = {
    # Mount NFS share from theoden
    nfs-client.enable = true;

    # Tailscale client (not exit node - Mullvad handles regular traffic).
    #
    # tailscaled runs INSIDE the Mullvad tunnel (excludeFromMullvad = false).
    # Its DERP/WG traffic goes to erebor's public IP through Mullvad, which
    # works fine post-ADR-002 (Headscale on erebor, no NAT hairpin). Excluding
    # it caused four postmortems; see ADR-004. Reaching tailnet IPs from
    # unmarked local processes is handled by the mullvad-tailscale-bypass
    # service below (main-table CGNAT route + ct-mark fixup), not exclusion.
    tailscale = {
      enable = true;
      excludeFromMullvad = false;
      operator = "ammar";
    };

    # Mullvad custom DNS — LAN resolvers ONLY, never a public fallback.
    #
    # When Mullvad is handed a mix of LAN and public DNS servers, it filters
    # the LAN ones out before publishing to systemd-resolved on wg0-mullvad
    # (they aren't reachable via the WG tunnel) and keeps only the public one.
    # Combined with wg0-mullvad's `~.` catch-all routing domain, that sends
    # every DNS query to a public resolver, which bypasses AdGuard's
    # split-DNS rewrite for ts.dimensiondoor.xyz — breaking Tailscale login
    # because we'd then try to NAT-hairpin our own WAN IP (which OPNsense
    # can't do). See postmortem 2026-04-07 and the 2026-04-10 regression.
    #
    # Do NOT re-point this at `config.networking.nameservers` — the two
    # lists look alike but have opposite semantics (fault-tolerant fallback
    # vs. must-exclude-tunnel-reachable).
    privacy.mullvadCustomDns = [
      "192.168.1.53" # AdGuard HA VIP
      "192.168.1.27" # theoden AdGuard
      "192.168.1.21" # boromir AdGuard
    ];
  };

  # Sunshine dedicated stream connector (DP-3): HDR-capable fake EDID +
  # force-enabled preferred mode. amdgpu is in initrd, so the EDID must be too.
  hardware.display = {
    edid.packages = [ sunshineEdid ];
    outputs."DP-3" = {
      edid = "${sunshineEdidName}.bin";
      mode = "1280x800@90e";
    };
  };
  boot.initrd.extraFirmwarePaths = [ "edid/${sunshineEdidName}.bin" ];

  # Compressed RAM swap, used before the NVMe swap file (higher priority by default).
  zramSwap = {
    enable = true;
    memoryPercent = 50;
    algorithm = "zstd";
  };

  networking = {
    hostName = "ammars-pc";

    # pi-web backend for the k8s Traefik edge (see ADR-006).
    firewall.interfaces.eno1.allowedTCPPorts = [ 31415 ];

    # Mullvad routes RFC1918 through its tunnel. Keep Denethor's one allowed
    # admin path on the LAN after every NetworkManager reconnect.
    networkmanager.dispatcherScripts = [
      {
        source = pkgs.writeShellScript "denethor-route" ''
          [ "$1" = eno1 ] && [ "$2" = up ] || exit 0
          ip route replace 10.30.30.10/32 via 192.168.1.1 dev eno1
        '';
      }
    ];

    # Wake-on-LAN via wakeOnLan.enable no-ops on this NIC driver (nixpkgs#415213:
    # `ethtool` stays `Wake-on: d` despite the option). Applied manually via the
    # systemd service + udev rule below instead. NIC keeps PHY powered in S3 so
    # `wakeonlan 30:c5:99:26:f4:c5` from another LAN host can resume the box.
    # Requires BIOS: WoL/PCI power-up = on, ErP = off, Deep Sx = off.
    # Verify post-reboot: `sudo ethtool eno1 | grep Wake-on` should show `g`.
    # Tailscale bypass is loaded via systemd (see systemd.services.mullvad-tailscale-bypass)
    # because networking.nftables.tables requires networking.nftables.enable which
    # switches the entire firewall backend and breaks iptables-nft rules (Docker, Tailscale).
  };
  # Make Tailscale coexist with Mullvad without the cgroup exclusion. See ADR-004.
  #
  # tailscaled is NOT excluded from Mullvad (modules.tailscale.excludeFromMullvad
  # = false). Two independent paths need help, both fixed by nft ct/meta marks
  # (no ordered ip rule; underlay needs type-route re-fib, overlay stays filter):
  #
  # 1. tailscaled's underlay (DERP / WireGuard to peers) has SO_MARK 0x80000.
  #    Mullvad's tunnel-catch can initially select wg0-mullvad. The route hook
  #    below sets both ct mark 0xf41 and routing mark 0x6d6f6c65, then Linux
  #    picks eno1 instead. Both marks are needed for Mullvad's firewall.
  #
  # 2. Unmarked local processes → tailnet CGNAT (curl/vault-agent →
  #    100.64.0.21): Mullvad's unmarked-catch `ip rule` pulls these into the
  #    tunnel, where CGNAT is unroutable → blackhole. Mullvad adds its rules
  #    with NO fixed priority (talpid RuleHeader::default()), so a
  #    fixed-priority bypass can never durably win (the 2026-07-11 incident).
  #    But Mullvad always also adds a `lookup main suppress_prefixlength 0`
  #    rule ABOVE its tunnel-catch; a /10 route in MAIN is resolved by that
  #    suppress rule before the tunnel-catch is consulted. So route CGNAT via
  #    a main-table route (drift-immune) + both Mullvad marks for acceptance.
  #
  # Do NOT use networking.nftables.enable — switches firewall backend and
  # breaks iptables-nft (Docker, Tailscale).
  systemd = {
    # Wake from suspend for the 03:45 store optimise (idle-scheduled in
    # base.nix). swayidle's 30-min idle timeout should re-suspend afterwards;
    # if the machine stays awake overnight instead, add a guarded re-suspend.
    timers.nix-optimise.timerConfig.WakeSystem = true;

    services = {
      # Mark and reroute underlay BEFORE tailscaled authenticates. Otherwise
      # Mullvad drops excluded traffic that still leaves through wg0-mullvad.
      # This needs no tailscale0, so it can safely order before tailscaled.
      mullvad-tailscale-fixup = {
        description = "Mark Tailscale traffic for Mullvad's firewall";
        after = [ "mullvad-daemon.service" ];
        wants = [ "mullvad-daemon.service" ];
        before = [ "tailscaled.service" ];
        wantedBy = [
          "multi-user.target"
          "tailscaled.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = pkgs.writeShellScript "mullvad-tailscale-fixup-start" ''
            ${pkgs.nftables}/bin/nft delete table inet mullvad-mark-fixup 2>/dev/null || true
            ${pkgs.nftables}/bin/nft -f - <<'NFT'
            table inet mullvad-mark-fixup {
              # Filter marks land after the first route pick. SO_MARK 0x80000
              # underlay already chose wg; Mullvad then drops marked excluded
              # traffic oif wg. type route at -149 re-fibs underlay only.
              # Keep 100.64/fd7a in filter — route-hook marks would re-fib
              # overlay out eno1 and break CGNAT.
              chain underlay {
                type route hook output priority -149; policy accept;
                meta mark and 0xff0000 == 0x80000 ct mark set 0x00000f41 meta mark set 0x6d6f6c65
              }
              # Tailscale's mangle CONNMARK --save-mark (mask 0xff0000) copies the 0x6f
              # byte of Mullvad's meta mark into the ct mark. Mullvad matches
              # ct mark == 0xf41 exactly, so the reply (e.g. WoW's SYN-ACK) is dropped.
              chain output {
                type filter hook output priority -10; policy accept;
                ct mark and 0x0000ffff == 0x00000f41 ct mark set 0x00000f41
                ip daddr 100.64.0.0/10 ct mark set 0x00000f41 meta mark set 0x6d6f6c65
                ip6 daddr fd7a:115c:a1e0::/48 ct mark set 0x00000f41 meta mark set 0x6d6f6c65
              }
              chain input {
                type filter hook input priority -100; policy accept;
                ct mark and 0x0000ffff == 0x00000f41 ct mark set 0x00000f41
                ip saddr 100.64.0.0/10 ct mark set 0x00000f41 meta mark set 0x6d6f6c65
                ip6 saddr fd7a:115c:a1e0::/48 ct mark set 0x00000f41 meta mark set 0x6d6f6c65
              }
              # Mullvad marks excluded traffic after its source address is chosen.
              # Fix packets leaving eno1 with the tunnel IP instead of the LAN IP.
              chain postrouting {
                type nat hook postrouting priority 99; policy accept;
                oifname "eno1" meta mark 0x6d6f6c65 masquerade
              }
            }
            NFT
          '';
          ExecStop = "-${pkgs.nftables}/bin/nft delete table inet mullvad-mark-fixup";
        };
      };

      # Main-table CGNAT route so unmarked processes (curl/vault-agent) reach
      # tailnet peers. Needs tailscale0, so it runs AFTER tailscaled is up.
      mullvad-tailscale-route = {
        description = "Route Tailscale CGNAT via tailscale0 past Mullvad";
        after = [ "tailscaled.service" ];
        # Re-run if tailscaled restarts — that tears down tailscale0 and flushes
        # this route.
        partOf = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" ];
        # A slow link must recover without a manual service restart.
        unitConfig.StartLimitIntervalSec = 0;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 5;
          # tailscaled.service being "started" doesn't mean tailscale0 exists;
          # `ip route ... dev tailscale0` fails "Device for nexthop is not up".
          ExecStartPre = pkgs.writeShellScript "wait-for-tailscale0" ''
            for _ in $(seq 1 60); do
              if [ -n "$(${pkgs.iproute2}/bin/ip -o link show up dev tailscale0 2>/dev/null)" ]; then
                exit 0
              fi
              sleep 1
            done
            exit 1
          '';
          ExecStart = pkgs.writeShellScript "mullvad-tailscale-route-start" ''
            set -euo pipefail
            ip=${pkgs.iproute2}/bin/ip
            # Resolved by Mullvad's own suppress rule, so immune to its drift.
            $ip    route replace 100.64.0.0/10 dev tailscale0
            $ip -6 route replace fd7a:115c:a1e0::/48 dev tailscale0 2>/dev/null || true
          '';
          ExecStop = pkgs.writeShellScript "mullvad-tailscale-route-stop" ''
            ip=${pkgs.iproute2}/bin/ip
            $ip    route del 100.64.0.0/10 dev tailscale0 2>/dev/null || true
            $ip -6 route del fd7a:115c:a1e0::/48 dev tailscale0 2>/dev/null || true
            exit 0
          '';
        };
      };

      # Re-apply both after mullvad-daemon restarts (it re-inits its rule set).
      mullvad-daemon.serviceConfig.ExecStartPost = [
        "+${pkgs.systemd}/bin/systemctl --no-block try-restart mullvad-tailscale-fixup.service mullvad-tailscale-route.service"
      ];

      # Wake-on-LAN: re-apply magic-packet policy at boot and on every link add.
      # networking.interfaces.eno1.wakeOnLan.enable is a no-op on this driver (see comment above).
      wake-on-lan = {
        description = "Enable Wake-on-LAN (magic packet) on eno1";
        after = [ "network-pre.target" ];
        wants = [ "network-pre.target" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.ethtool}/bin/ethtool -s eno1 wol g";
        };
      };

      # Plan 2026-08-19 Phase 10: no store maintenance while the desktop
      # session is unlocked. Applies to both nix-optimise and nix-gc;
      # timer settings (03:45 window, RandomizedDelaySec, WakeSystem) and
      # the idle scheduling from base.nix are untouched.
      # A skip simply misses this timer window: optimise retries the next
      # day (03:45), gc the next week (weekly timer). That is accepted
      # policy — no retry timers are added.
      nix-optimise.serviceConfig.ExecCondition = "${nixMaintenanceGate}";
      nix-gc.serviceConfig.ExecCondition = "${nixMaintenanceGate}";
    };

    user.services = {
      sunshine.serviceConfig.ExecStopPost = "${corectrlLeaseHelper} release sunshine";
      gamemoded.serviceConfig.ExecStopPost = "${corectrlLeaseHelper} release gamemode";
    };
  };

  environment.systemPackages = with pkgs; [
    signal-desktop
    cifs-utils
    brave # fallback during brave-origin transition
    ammarsPcAutoDeployGuard # /run/current-system/sw/bin hook for the HM guard
  ];

  # Plan 2026-08-19 Phase 9: re-check the auto-deploy marker before any
  # activation mutates the system. No deps → runs in the first activation
  # layer, ahead of etc/users writes. Absent marker exits 0 immediately.
  system.activationScripts.ammarsPcAutoDeployGuard.text = ''
    ${ammarsPcAutoDeployGuard}/bin/ammars-pc-auto-deploy-guard || exit $?
  '';

  virtualisation.docker.enable = true;

  services = {
    udev = {
      enable = true;
      extraRules = ''
        # Re-apply WoL on NIC (re)bind — driver resets the flag on link flap.
        ACTION=="add", SUBSYSTEM=="net", KERNEL=="eno1", RUN+="${pkgs.ethtool}/bin/ethtool -s eno1 wol g"
      '';
    };
    # a11y bus for Pi computer-use / Cua Driver UI automation.
    gnome.at-spi2-core.enable = true;
    sunshine = {
      enable = true;
      autoStart = true;
      capSysAdmin = true;
      openFirewall = true;
      # Linux HDR capture requires KMS; capSysAdmin above grants its DRM access.
      settings = {
        capture = "kms";
        global_prep_cmd = builtins.toJSON [
          {
            do = "${sunshineDisplayHelper} setup";
            undo = "${sunshineDisplayHelper} restore";
            elevated = false;
          }
        ];
      };
    };
  };

  gaming.enable = true;
  users.users.ammar.extraGroups = [ "gamemode" ];

  moondeck = {
    enable = true;
    sunshine.enable = true;
  };

  desktop.niri.enable = true;

  opendeck.enable = true;

  programs = {
    # Experimental HDR fork — https://github.com/niri-wm/niri/discussions/1128
    niri.package = pkgs.niri-hdr;

    # Desktop-only: shared gaming aspect enables GameMode, but only this host
    # has CoreCtrl's Gaming manual profile.
    gamemode.settings.custom = {
      start = "${corectrlLeaseHelper} acquire gamemode";
      end = "${corectrlLeaseHelper} release gamemode";
      script_timeout = 30;
    };

    ssh.knownHosts = {
      "theoden.lan".publicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINAzH8WouJOjPIrJH3ngAxWaSEw6YLDREAbFxIgr7mjX";
      "boromir.lan".publicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEsPlw7G8qNx5esED6AHc6EQhZk0nuLxfwh1IlZ1k5Nb";
    };

    # Brave browser - disable DoH since OPNsense handles DNS with Mullvad DoT
    brave = {
      enable = true;
      package = pkgs.brave-origin;
      features.sync = true;
      features.aiChat = true;
      doh.enable = false; # Use system DNS (router-level encryption)
      searchEngine = {
        enable = true;
        searchUrl = "https://searxng.lan/search?q={searchTerms}";
        suggestUrl = "https://searxng.lan/autocompleter?q={searchTerms}";
      };
    };
  };

}
