# Comin GitOps pull-deploy for always-on servers.
#
# Comin evaluates locally and asks the target Nix daemon to build. Attic and
# configured remote builders may satisfy that build. There is no automatic
# health rollback: suspend this service before a manual deploy-rs recovery so
# Comin does not immediately restore the current Git state.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  cfg = config.modules.comin;
  lanHosts = import ../../lib/hosts.nix;
  rebootCfg = cfg.autoReboot;

  metricsAddr = if cfg.listenAddress == "" then "127.0.0.1" else cfg.listenAddress;

  autoRebootScript = pkgs.writeShellScript "comin-auto-reboot" ''
    set -eu
    log() { echo "comin-auto-reboot: $*"; }

    metrics_url="http://${metricsAddr}:4243/metrics"
    log "querying $metrics_url"

    metrics=$(${pkgs.curl}/bin/curl -fsS --max-time 10 "$metrics_url") || {
      log "metrics fetch failed; skipping reboot"
      exit 0
    }

    need=$(printf '%s\n' "$metrics" | ${pkgs.gawk}/bin/awk '
      /^comin_need_to_reboot([ {]|$)/ { print $NF; exit }
    ')
    if [ -z "$need" ]; then
      log "comin_need_to_reboot missing; skipping reboot"
      exit 0
    fi
    state=/var/lib/comin-auto-reboot/pending-since
    prom_dir=/var/lib/comin-gate/textfile
    now=$(date +%s)
    write_metrics() {
      [ -d "$prom_dir" ] || return 0
      printf '%s\n' \
        "# HELP comin_auto_reboot_pending_since_seconds When Comin first reported need_to_reboot (0 = not pending)." \
        "# TYPE comin_auto_reboot_pending_since_seconds gauge" \
        "comin_auto_reboot_pending_since_seconds $1" \
        "# HELP comin_auto_reboot_deadline_seconds After this, auto-reboot ignores open sessions (0 = none)." \
        "# TYPE comin_auto_reboot_deadline_seconds gauge" \
        "comin_auto_reboot_deadline_seconds $2" > "$prom_dir/comin_auto_reboot.prom.tmp"
      mv "$prom_dir/comin_auto_reboot.prom.tmp" "$prom_dir/comin_auto_reboot.prom"
    }

    case "$need" in
      1|1.0) log "comin_need_to_reboot=$need" ;;
      *)
        log "comin_need_to_reboot=$need; skipping reboot"
        rm -f "$state"
        write_metrics 0 0
        exit 0
        ;;
    esac

    [ -s "$state" ] || echo "$now" > "$state"
    pending_since=$(cat "$state")
    ${
      if rebootCfg.deadlineDays == null then
        "deadline=0"
      else
        "deadline=$((pending_since + ${toString rebootCfg.deadlineDays} * 86400))"
    }
    write_metrics "$pending_since" "$deadline"

    uptime_sec=$(${pkgs.gawk}/bin/awk '{ print int($1) }' /proc/uptime)
    if [ "$uptime_sec" -le ${toString rebootCfg.minUptimeSec} ]; then
      log "uptime ''${uptime_sec}s <= minUptimeSec ${toString rebootCfg.minUptimeSec}; skipping reboot"
      exit 0
    fi
    log "uptime ''${uptime_sec}s ok"

    sessions_out=$(${pkgs.systemd}/bin/loginctl list-sessions --no-legend || true)
    if [ -n "$sessions_out" ]; then
      if [ "$deadline" -eq 0 ] || [ "$now" -lt "$deadline" ]; then
        log "active session(s) present; skipping reboot"
        printf '%s\n' "$sessions_out"
        exit 0
      fi
      log "reboot pending since $(date -d "@$pending_since" -Is); deadline passed, rebooting despite session(s)"
      printf '%s\n' "$sessions_out"
      ${pkgs.util-linux}/bin/wall "Reboot pending since $(date -d "@$pending_since" +%F): rebooting in 30 seconds." || true
      sleep 30
    else
      log "no active sessions"
    fi

    ${lib.optionalString (rebootCfg.preRebootCheck != null) ''
      log "running preRebootCheck"
      if ! (
      ${rebootCfg.preRebootCheck}
      ); then
        log "preRebootCheck failed; skipping reboot"
        exit 0
      fi
      log "preRebootCheck ok"
    ''}

    ${lib.optionalString (rebootCfg.preRebootAction != null) ''
      log "running preRebootAction"
      if ! (
      ${rebootCfg.preRebootAction}
      ); then
        log "preRebootAction failed; skipping reboot"
        exit 0
      fi
      log "preRebootAction ok"
    ''}

    log "rebooting"
    ${pkgs.systemd}/bin/systemctl reboot
  '';
in
{
  imports = [ inputs.comin.nixosModules.comin ];

  options.modules.comin = {
    enable = lib.mkEnableOption "Comin GitOps pull deployment";

    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = lanHosts.${config.networking.hostName} or "";
      defaultText = lib.literalExpression ''lanHosts.''${config.networking.hostName} or ""'';
      description = ''
        Address for the Prometheus exporter (port 4243). Defaults to this
        host's LAN IP. Empty listens on all interfaces; pair that with a
        narrow firewall (do not expose the exporter on a public NIC).
      '';
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open TCP 4243 on the global NixOS firewall.";
    };

    autoReboot = {
      enable = lib.mkEnableOption "unattended reboot when Comin reports need_to_reboot";

      calendar = lib.mkOption {
        type = lib.types.str;
        default = "*-*-* 04:00:00";
        description = "systemd OnCalendar for the auto-reboot timer.";
      };

      minUptimeSec = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 3600;
        description = "Skip reboot when host uptime is at or below this many seconds.";
      };

      deadlineDays = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = 7;
        description = ''
          Days a reboot may stay pending before open login sessions stop
          blocking it. Idle herdr/pi/SSH sessions otherwise block reboots
          forever. The CominRebootDeadlineSoon alert warns a day ahead.
          null keeps the old behaviour (sessions always block).
          preRebootCheck and preRebootAction still apply.
        '';
      };

      preRebootCheck = lib.mkOption {
        type = lib.types.nullOr lib.types.lines;
        default = null;
        description = ''
          Optional extra shell check that must exit 0 to allow reboot.
          Non-zero skips the reboot (main unit still exits 0).
        '';
      };

      preRebootAction = lib.mkOption {
        type = lib.types.nullOr lib.types.lines;
        default = null;
        description = ''
          Optional preparation that must complete before the reboot request.
          Non-zero skips the reboot (main unit still exits 0).
        '';
      };
    };

    ciGate = {
      enable = lib.mkEnableOption "NixCI + cache.nix-ci.com build and deploy confirmer gate";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = cfg.openFirewall -> cfg.listenAddress != "";
          message = "modules.comin.openFirewall requires a non-empty listenAddress; an empty address listens on all interfaces and the firewall would expose the exporter on every NIC.";
        }
      ];

      services.comin = {
        enable = true;
        debug = false;
        desktop.enable = false;
        # Comin keeps a system-profiles/comin-N-link (a GC root for a whole
        # system) for every deployment in its history, so deployment_capacity
        # (default 12), not the smaller capacities, bounds how many old systems
        # stay alive. It must exceed the sum of the other three; these are the
        # minimums Comin allows. aragorn reached 95% disk on 10 profiles.
        retention = {
          deployment_boot_entry_capacity = 2;
          deployment_successful_capacity = 1;
          deployment_any_capacity = 4;
          deployment_capacity = 8;
        };
        exporter = {
          listen_address = cfg.listenAddress;
          port = 4243;
          openFirewall = false;
        };
        remotes = [
          {
            name = "origin";
            # Public remote; no repository token is needed.
            url = "https://codeberg.org/ananjiani/infra.git";
            branches = {
              main = {
                name = "main";
                operation = "switch";
              };
              testing = {
                # Default name is testing-''${hostname}; operation test.
                operation = "test";
              };
            };
          }
        ];
      };

      networking.firewall.allowedTCPPorts = lib.mkIf cfg.openFirewall [ 4243 ];

      # The exporter may bind an address that appears late (e.g. Erebor's
      # Tailscale IP). Wait for the network, and when binding still fails keep
      # retrying every 5s instead of hitting the systemd start limit and
      # leaving the agent dead until the next reboot.
      systemd.services.comin = {
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        unitConfig.StartLimitIntervalSec = 0;
        serviceConfig.RestartSec = 5;
      };
    })

    (lib.mkIf (cfg.enable && rebootCfg.enable) {
      systemd.services.comin-auto-reboot = {
        description = "Reboot when Comin reports a needed reboot";
        path = [
          pkgs.curl
          pkgs.gawk
          pkgs.coreutils
          pkgs.systemd
        ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = autoRebootScript;
          TimeoutStartSec = "240s";
          StateDirectory = "comin-auto-reboot";
        };
      };

      systemd.timers.comin-auto-reboot = {
        description = "Daily Comin need-to-reboot check";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = rebootCfg.calendar;
          Persistent = false;
          Unit = "comin-auto-reboot.service";
        };
      };
    })

    (lib.mkIf (cfg.enable && cfg.ciGate.enable) {
      assertions = [
        {
          assertion = lib.lists.allUnique config.services.prometheus.exporters.node.enabledCollectors;
          message = "services.prometheus.exporters.node.enabledCollectors must not repeat collectors; node_exporter rejects repeated --collector.* flags.";
        }
      ];

      services = {
        comin = {
          buildConfirmer = {
            mode = "manual";
          };
          deployConfirmer = {
            mode = "manual";
          };
        };
        prometheus.exporters.node = {
          # textfile is enabled by default; only set the directory.
          extraFlags = [ "--collector.textfile.directory=/var/lib/comin-gate/textfile" ];
        };
      };

      systemd = {
        tmpfiles.rules = [
          "d /var/lib/comin-gate 0755 root root -"
          "d /var/lib/comin-gate/textfile 0755 root root -"
        ];

        services.comin-ci-gate = {
          description = "Approve Comin builds and deploys from NixCI + cache.nix-ci.com";
          after = [
            "network-online.target"
            "comin.service"
          ];
          wants = [
            "network-online.target"
            "comin.service"
          ];
          serviceConfig = {
            Type = "oneshot";
            TimeoutStartSec = "180";
            PrivateTmp = true;
            ExecStart = "${pkgs.python3}/bin/python3 ${./comin-ci-gate.py}";
            Environment = [
              "GRPCURL=${pkgs.grpcurl}/bin/grpcurl"
              "COMIN_PROTO=${inputs.comin}/pkg/protobuf/services.proto"
              "COMIN_PROTO_IMPORT=${inputs.comin}/pkg/protobuf"
              "COMIN_GRPC_SOCK=${config.services.comin.grpc.unix_socket_path}"
              "NIXCI_URL_BASE=https://nix-ci.com/cb:ananjiani:infra"
              "CACHE_URL=https://cache.nix-ci.com"
              "NETRC=/run/secrets/nix_ci_netrc"
              "STATE_DIR=/var/lib/comin-gate/textfile"
              "GATE_HOSTNAME=${config.networking.hostName}"
              "CHECK_ATTR=checks.x86_64-linux.nixos-${config.networking.hostName}"
            ];
          };
        };

        timers.comin-ci-gate = {
          description = "Poll NixCI and cache readiness for Comin";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "30s";
            OnUnitInactiveSec = "60s";
            Persistent = false;
            Unit = "comin-ci-gate.service";
          };
        };
      };
    })
  ];
}
