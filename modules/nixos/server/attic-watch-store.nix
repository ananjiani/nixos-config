{
  config,
  lib,
  pkgs-stable,
  ...
}:

let
  cfg = config.services.attic-watch-store;
  hostname = config.networking.hostName;
  # Use localhost if we're on theoden (where atticd runs),
  # theoden's Tailscale IP for erebor (can't reach theoden.lan), otherwise theoden.lan
  endpoint =
    if hostname == "theoden" then
      "http://localhost:8080"
    else if hostname == "erebor" then
      "http://100.64.0.3:8080"
    else
      "http://theoden.lan:8080";
in
{
  options.services.attic-watch-store = {
    enable = lib.mkEnableOption "Attic watch-store service to push builds to binary cache";

    tokenFile = lib.mkOption {
      type = lib.types.path;
      description = "Path to file containing the Attic push token";
      default = config.sops.secrets.attic_push_token.path;
      defaultText = lib.literalExpression "config.sops.secrets.attic_push_token.path";
    };

    useSops = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether to declare the SOPS secret for the push token. Set to false if using vault-agent.";
    };

    upstreamCacheKeyNames = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "cache.nixos.org-1" ];
      description = "Signing key names of upstream caches that Attic clients should skip pushing";
    };
  };

  config = lib.mkIf cfg.enable {
    # Declare SOPS secret only if useSops is true
    sops.secrets.attic_push_token = lib.mkIf cfg.useSops {
      mode = "0400";
    };

    # watch-store holds the Nix DB big-lock shared forever, so a new Nix's one-time
    # DB migration (needs it exclusive) hangs bootloader install. Pause it first;
    # switch/test restart it via multi-user.target, boot leaves it off until reboot.
    # Theoden's watch-store uses a separate store, so it never holds this lock.
    system.preSwitchChecks.attic-watch-store-release-lock = lib.mkIf (hostname != "theoden") ''
      case "$2" in switch | boot | test) ${config.systemd.package}/bin/systemctl stop attic-watch-store.service || true ;; esac
    '';

    systemd.services.attic-watch-store = {
      description = "Attic Watch Store - Push builds to binary cache";
      after = [
        "network.target"
      ]
      ++ lib.optionals (hostname == "theoden") [
        "atticd.service"
        "attic-cache-config.service"
      ];
      requires = lib.optionals (hostname == "theoden") [ "attic-cache-config.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs-stable.attic-client ];
      restartTriggers = [
        (pkgs-stable.writeText "attic-upstream-cache-key-names.json" (
          builtins.toJSON cfg.upstreamCacheKeyNames
        ))
      ];
      serviceConfig = {
        Type = "simple";
        Restart = "always";
        RestartSec = "10s";
      };
      script = ''
        # Configure Attic with the push token
        mkdir -p ~/.config/attic
        cat > ~/.config/attic/config.toml << EOF
        default-server = "local"

        [servers.local]
        endpoint = "${endpoint}"
        token = "$(cat ${cfg.tokenFile})"
        EOF
        chmod 600 ~/.config/attic/config.toml

        # Watch store and push new paths to middle-earth cache
        exec attic watch-store local:middle-earth
      '';
    };
  };
}
