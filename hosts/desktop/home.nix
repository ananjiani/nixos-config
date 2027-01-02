{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:

let
  autoDeployRevision = inputs.self.rev or "";
  # DP-2 (HDR ultrawide) output block lives in a writable include so HDR can be
  # toggled at runtime. niri looks up outputs by first-match with no merging, so
  # the block must exist ONLY here (not in programs.niri.settings.outputs), else
  # a duplicate would shadow this one. hdr-on/hdr-off swap this file and niri
  # live-reloads. mode="auto" keeps the SDR desktop clean; mode="on" makes DP-2
  # advertise HDR upfront (needed by games that probe HDR only at swapchain
  # creation, e.g. AC4 — auto's chicken-and-egg never engages for them).
  # reference-luminance = nits that SDR white (1.0) maps to while DP-2 is in HDR
  # mode, and the reference white of the blend space the game's HDR is composited
  # into. 203 is the BT.2408 default; raise if HDR looks washed/lifted, lower if
  # crushed. Panel is DisplayHDR True Black 400 (EDID: 400 peak / 248 avg).
  hdrReferenceLuminance = 203;
  # Match monitors by make/model/serial, not connector, so replugging cables into
  # different ports can't swap their positions.
  ultrawide = "Samsung Electric Company Odyssey G93SC HNTW800771";
  monitor4k = "Dell Inc. DELL S2721QS CLT7M43";
  monitor1440 = "Dell Inc. Dell S2417DG #ASPm736iU83d"; # serial differs over HDMI (RFNPC74O08FU)
  dp2Fragment =
    hdrMode:
    pkgs.writeText "niri-dp2-${hdrMode}.kdl" ''
      output "${ultrawide}" {
          hdr mode="${hdrMode}" {
              reference-luminance ${toString hdrReferenceLuminance}
          }
          scale 1.000000
          transform "normal"
          position x=0 y=1440
          mode "5120x1440@240.000"
          variable-refresh-rate on-demand=true
      }
    '';
  dp2Auto = dp2Fragment "auto";
  dp2On = dp2Fragment "on";
  hdrFragmentPath = "$HOME/.config/niri/hdr.kdl";
  sunshineFragmentPath = "$HOME/.config/niri/sunshine.kdl";
  hdrOn = pkgs.writeShellScriptBin "hdr-on" ''
    install -m 0644 ${dp2On} "${hdrFragmentPath}"
    echo "DP-2 HDR: on (niri live-reloads)"
  '';
  hdrOff = pkgs.writeShellScriptBin "hdr-off" ''
    install -m 0644 ${dp2Auto} "${hdrFragmentPath}"
    echo "DP-2 HDR: auto"
  '';
  gamescopeClipboardBridge = pkgs.writeShellApplication {
    name = "gamescope-clipboard-bridge";
    # ShellCheck cannot see cleanup's indirect trap calls.
    excludeShellChecks = [ "SC2329" ];
    text = ''
      host_wayland=$1
      shift
      watcher=
      cleanup() {
        if [ -n "''${watcher:-}" ]; then
          kill "$watcher" 2>/dev/null || true
          wait "$watcher" 2>/dev/null || true
          watcher=
        fi
      }
      trap cleanup EXIT
      trap "cleanup; exit 129" HUP
      trap "cleanup; exit 130" INT
      trap "cleanup; exit 143" TERM
      if [ -n "$host_wayland" ]; then
        # DISPLAY is Gamescope nested Xwayland; paste from host Wayland into it.
        WAYLAND_DISPLAY="$host_wayland" ${pkgs.wl-clipboard}/bin/wl-paste --type text --watch ${pkgs.xclip}/bin/xclip -selection clipboard -in &
        watcher=$!
      fi
      # Restore Steam overlay/GameMode libs for the game; watcher kept the sanitized env.
      if [ "''${GAMESCOPE_ORIGINAL_LD_LIBRARY_PATH+x}" = x ]; then
        export LD_LIBRARY_PATH="$GAMESCOPE_ORIGINAL_LD_LIBRARY_PATH"
      fi
      if [ "''${GAMESCOPE_ORIGINAL_LD_PRELOAD+x}" = x ]; then
        export LD_PRELOAD="$GAMESCOPE_ORIGINAL_LD_PRELOAD"
      fi
      unset GAMESCOPE_ORIGINAL_LD_LIBRARY_PATH GAMESCOPE_ORIGINAL_LD_PRELOAD
      status=0
      "$@" || status=$?
      exit "$status"
    '';
  };
  # Shared Gamescope launcher: resolution/Sunshine defaults + optional HDR + host
  # Wayland → nested Xwayland clipboard bridge. GameMode stays outside these wrappers.
  mkGamescopeWrapper =
    {
      name,
      hdr,
    }:
    let
      inner = pkgs.writeShellApplication {
        inherit name;
        text = ''
          width=5120
          height=1440
          refresh=240
          ${
            if hdr then
              ''
                hdr_args=(--hdr-enabled)
                game_env=(${pkgs.coreutils}/bin/env ENABLE_HDR_WSI=1 DXVK_HDR=1)
              ''
            else
              ''
                hdr_args=()
                game_env=(${pkgs.coreutils}/bin/env -u ENABLE_HDR_WSI -u DXVK_HDR)
              ''
          }

          if [ -f "${sunshineFragmentPath}" ]; then
            if ${pkgs.gnugrep}/bin/grep -Fq 'mode custom=true "1280x800@90"' "${sunshineFragmentPath}"; then
              width=1280
              height=800
              refresh=90
            elif ${pkgs.gnugrep}/bin/grep -Fq 'mode custom=true "1920x1080@120"' "${sunshineFragmentPath}"; then
              width=1920
              height=1080
              refresh=120
            else
              echo "unsupported Sunshine niri fragment" >&2
              exit 1
            fi
            ${
              if hdr then
                ''
                  if ! ${pkgs.gnugrep}/bin/grep -Fq 'hdr mode="on"' "${sunshineFragmentPath}"; then
                    hdr_args=()
                    game_env=(${pkgs.coreutils}/bin/env -u ENABLE_HDR_WSI -u DXVK_HDR)
                  fi
                ''
              else
                ""
            }
          else
            ${
              if hdr then
                ''
                  ${hdrOn}/bin/hdr-on
                  trap '${hdrOff}/bin/hdr-off' EXIT
                  sleep 1
                ''
              else
                ":"
            }
          fi

          # Capture host Wayland before Gamescope replaces the session display.
          host_wayland="''${WAYLAND_DISPLAY:-}"

          ${pkgs.gamescope}/bin/gamescope \
            -W "$width" -H "$height" -w "$width" -h "$height" -r "$refresh" -f \
            "''${hdr_args[@]}" --force-grab-cursor --virtual-connector-strategy PerWindow \
            -- "''${game_env[@]}" ${gamescopeClipboardBridge}/bin/gamescope-clipboard-bridge "$host_wayland" "$@"
        '';
      };
    in
    # Steam FHS injects old glibc via LD_LIBRARY_PATH; this flake's Bash is newer
    # and SIGABRTs. /bin/sh from Steam's FHS matches those libs; clear them only
    # for wrapper tools, then restore before the game (see clipboard bridge).
    pkgs.writeScriptBin name ''
      #!/bin/sh
      unset GAMESCOPE_ORIGINAL_LD_LIBRARY_PATH GAMESCOPE_ORIGINAL_LD_PRELOAD
      if [ "''${LD_LIBRARY_PATH+x}" = x ]; then
        export GAMESCOPE_ORIGINAL_LD_LIBRARY_PATH="$LD_LIBRARY_PATH"
      fi
      if [ "''${LD_PRELOAD+x}" = x ]; then
        export GAMESCOPE_ORIGINAL_LD_PRELOAD="$LD_PRELOAD"
      fi
      unset LD_LIBRARY_PATH LD_PRELOAD
      exec ${inner}/bin/${name} "$@"
    '';
  gamescopeSdr = mkGamescopeWrapper {
    name = "gamescope-sdr";
    hdr = false;
  };
  gamescopeHdr = mkGamescopeWrapper {
    name = "gamescope-hdr";
    hdr = true;
  };
  mkGamescopeDesktop =
    {
      name,
      desktopName,
      command,
    }:
    pkgs.makeDesktopItem {
      name = "${name}-gamescope";
      desktopName = "${desktopName} (Gamescope)";
      exec = "${pkgs.gamemode}/bin/gamemoderun ${gamescopeSdr}/bin/gamescope-sdr ${config.home.profileDirectory}/bin/${command}";
      categories = [ "Game" ];
    };
  octowowGamescope = mkGamescopeDesktop {
    name = "octowow";
    desktopName = "OctoWoW";
    command = "octo-launcher";
  };
  swgrGamescope = mkGamescopeDesktop {
    name = "swgr";
    desktopName = "SWG Restoration";
    command = "swg-restoration";
  };
  tlopoGamescope = mkGamescopeDesktop {
    name = "tlopo";
    desktopName = "The Legend of Pirates Online";
    command = "tlopo";
  };
  # Upstream static pi-web binary — web UI for local Pi coding-agent sessions.
  # HTTPS edge lives in k8s Traefik (see ADR-006); this binds to the desktop's
  # LAN IP and is protected by PI_WEB_TOKEN from ~/.config/pi-web/env (never in
  # the store).
  # Reduced scope (ADR-006): the standalone binary is used WITHOUT the upstream
  # Pi package extensions/skills, so /web, /remote, /refresh, the token
  # commands, the ask-user tool, and the memory skill are unavailable in
  # terminal Pi; browser chat works, and returning to the terminal means
  # reopening/resuming the session rather than /refresh.
  piWeb = pkgs.stdenvNoCC.mkDerivation {
    pname = "pi-web";
    version = "0.0.1-beta.34";
    src = pkgs.fetchurl {
      url = "https://github.com/ygncode/pi-web/releases/download/v0.0.1-beta.34/pi-web-linux-amd64";
      hash = "sha256-SQsdtyHNBfNECq3w/4SdBd32jcWl3xUTbeRv7gkve9I=";
    };
    dontUnpack = true;
    installPhase = ''
      install -Dm755 $src $out/bin/pi-web
    '';
  };
  # pi-web's in-app updater tries to imperatively `pi install
  # npm:@ygncode/pi-web@beta`, which would fight the Nix-managed binary above.
  # This shim (first in the service PATH) blocks only that; every other
  # invocation — including the `pi --mode rpc` workers pi-web spawns — execs
  # the real pi.
  piShim = pkgs.writeShellScriptBin "pi" ''
    if [ "''${1:-}" = "install" ]; then
      for arg in "$@"; do
        case "$arg" in
          "npm:@ygncode/pi-web"*)
            echo "pi-web is Nix-managed (hosts/desktop/home.nix); refusing 'pi install $arg'. Bump the pinned version there instead." >&2
            exit 1
            ;;
        esac
      done
    fi
    # Managed wrapper (telemetry/Wayland env), not raw pkgs.llm-agents.pi.
    # That wrapper execs the real binary — no recursion through this shim.
    exec ${config.programs.pi-coding-agent.package}/bin/pi "$@"
  '';
  # Idempotent PI_WEB_TOKEN provisioning: keep a valid existing token, replace
  # only a missing/malformed PI_WEB_TOKEN line, preserve unrelated env lines,
  # never print the token. Nonzero exit fails HM activation.
  piWebEnvSetup = pkgs.writeShellScript "pi-web-env-setup" ''
    set -euo pipefail
    umask 077
    dir="$HOME/.config/pi-web"
    env_file="$dir/env"
    mkdir -p "$dir"
    chmod 0700 "$dir"
    token_lines=0
    if [ -e "$env_file" ]; then
      if token_lines="$(grep -Ec '^[[:space:]]*PI_WEB_TOKEN=' "$env_file")"; then
        :
      else
        status=$?
        [ "$status" -eq 1 ] || exit "$status"
      fi
    fi
    if [ "$token_lines" -eq 1 ] && grep -Eqs '^PI_WEB_TOKEN=[0-9a-f]{64}$' "$env_file"; then
      chmod 0600 "$env_file"
      exit 0
    fi
    token="$(${pkgs.openssl}/bin/openssl rand -hex 32)"
    printf '%s' "$token" | grep -Eq '^[0-9a-f]{64}$'
    tmp="$(mktemp "$dir/env.XXXXXX")"
    if [ -f "$env_file" ]; then
      if grep -Ev '^[[:space:]]*PI_WEB_TOKEN=' "$env_file" > "$tmp"; then
        :
      else
        status=$?
        [ "$status" -eq 1 ] || exit "$status"
      fi
    fi
    printf 'PI_WEB_TOKEN=%s\n' "$token" >> "$tmp"
    mv "$tmp" "$env_file"
    chmod 0600 "$env_file"
  '';
  # Shadow Vesktop for CLI, app menu, and niri startup; preserve HM's Vencord override.
  vesktopWrapper = lib.hiPrio (
    pkgs.writeShellScriptBin "vesktop" ''
      exec /run/wrappers/bin/mullvad-exclude ${
        (config.programs.vesktop.package.override {
          withSystemVencord = config.programs.vesktop.vencord.useSystem;
        })
      }/bin/vesktop "$@"
    ''
  );
  # systemd user units get a minimal PATH; pi sessions spawned by pi-web need
  # the usual user toolchains (npm globals, HM profile, setuid wrappers, ...).
  # piShim must come first so pi-web's updater can't bypass it.
  piWebLaunch = pkgs.writeShellScript "pi-web-launch" ''
    export PATH="${piShim}/bin:$HOME/.local/bin:$HOME/.npm-global/bin:${config.home.profileDirectory}/bin:/run/wrappers/bin:/run/current-system/sw/bin:$PATH"
    exec ${piWeb}/bin/pi-web -host 192.168.1.50
  '';
in
{
  # Enable SSH agent for SSH key management
  services = {
    ssh-agent.enable = true;
    syncthing.settings = {
      devices.framework13 = {
        id = "KISOSMG-24FT4H2-56MXI7C-BXPRLRT-6MJRCNE-WTE2L6I-TVV3TB7-CTK4HAN";
        addresses = [
          "tcp://100.64.0.6:22000"
          "dynamic"
        ];
      };
      folders.org-roam.devices = [ "framework13" ];
    };
  };

  # Thunar uses GTK bookmarks
  gtk.gtk3.bookmarks = [
    "file:///home/ammar/Documents/receipts-fall-frso-dallas"
    "file:///home/ammar/Downloads"
    "file:///home/ammar/Documents"
    "file:///home/ammar/.dotfiles"
    "file:///mnt"
    "file:///home/ammar/Documents/org-roam"
    "file:///home/ammar"
    "sftp://10.27.27.11/"
    "file:///home/ammar/Documents/org-roam/writing/blog"
    "file:///home/ammar/Documents/projects"
    "sftp://ammar@denethor.lan/ Denethor"
  ];

  # SSH askpass for passphrase prompts
  home = {
    packages = [
      pkgs.lxqt.lxqt-openssh-askpass
      # Runtime DP-2 HDR helpers (niri live-reloads hdr.kdl).
      hdrOn
      hdrOff
      gamescopeSdr
      gamescopeHdr
      octowowGamescope
      swgrGamescope
      tlopoGamescope
      piWeb
      vesktopWrapper
    ];
    sessionVariables.SSH_ASKPASS = "${pkgs.lxqt.lxqt-openssh-askpass}/bin/lxqt-openssh-askpass";
    shellAliases = {
      fab = ''BROWSER="flatpak run com.microsoft.Edge %s" mullvad-exclude fab'';
    };
  };

  imports = [
    inputs.herdr-hud.homeManagerModules.default
    ../_profiles/workstation/home.nix
    # crypto.nix is now imported via dendritic pattern in flake.nix
    ../../modules/home/config/sops.nix
    ../../modules/home/dev/tea.nix
    ../../modules/home/org-roam-sync.nix
  ];

  desktop = {
    niri = {
      enable = true;
      screenProfile = "ultrawide";
    };
    wallpaper.mode = lib.mkForce "fit";
    hyprland.persistentWorkspaces = {
      "DP-2" = [
        1
        2
        3
      ];
      "HDMI-A-1" = [ 4 ];
      "DP-1" = [ 5 ];
    };
  };

  piCodingAgent = {
    sleepInhibit.enable = true;
    computerUse = {
      enable = true;
      wayland = true;
    };
  };

  crypto = {
    enable = true;
    cakewallet.enable = true;
  };

  gaming = {
    enable = true;
    syncthing = {
      enable = true;
      device = "ammars-pc";
    };
    ludusavi.backupPath = "/home/ammar/Games/Saves/ammars-pc";
    octowow = {
      enable = true;
      prefixPath = "/mnt/nvme/Games/octowow/prefix";
    };
    swgr = {
      enable = true;
      prefixPath = "/mnt/nvme/Games/swgr/prefix";
    };
    tlopo = {
      enable = true;
      prefixPath = "/mnt/nvme/Games/tlopo/prefix";
    };
    wowForever = {
      enable = true;
      prefixPath = "/mnt/nvme/Games/wow/prefix";
      steamRuntime = "/mnt/nvme/SteamLibrary/steamapps/common/SteamLinuxRuntime_4/_v2-entry-point";
    };
  };

  moondeck = {
    enable = true;
    autostart = true; # headless mode via systemd
  };

  opendeck = {
    enable = true;
    # plugins = [ ]; # Add plugins later
    # seedProfiles = { }; # Add starter profiles later
  };

  # email = {
  #   enable = true;
  #   thunderbird = {
  #     enable = true;

  #     # Enable ALL hardened settings from thunderbird-user.js
  #     useHardenedUserJs = true;

  #     # Auto-start and minimize to tray (handled by birdtray)
  #     autostart = true;

  #     # Enable Birdtray for system tray integration on Linux
  #     birdtray.enable = true;

  #     userPrefs = {
  #       # ProtonMail Bridge certificate was accepted during setup
  #       # Can now use strict pinning (2) for better security
  #       # Note: If you have issues, temporarily set to 1
  #       "security.cert_pinning.enforcement_level" = 2;
  #     };
  #   };
  #   protonBridge = {
  #     enable = true;
  #     autostart = true;
  #   };
  #   accounts = {
  #     proton = {
  #       address = "ammar.nanjiani@pm.me";
  #       realName = "Ammar Nanjiani";
  #       primary = true;
  #       imap = {
  #         host = "127.0.0.1";
  #         port = 1143;
  #       };
  #       smtp = {
  #         host = "127.0.0.1";
  #         port = 1025;
  #       };
  #       thunderbirdProfiles = [ "default" ];
  #       # Password from SOPS - the ProtonMail Bridge generated password
  #       passwordFile = config.sops.secrets.proton_bridge_password.path;
  #     };
  #   };
  # };

  wayland.windowManager.hyprland.settings = {
    # experimental = {
    #   xx_color_management_v4 = true;
    # };
    monitor = [
      "desc:${ultrawide},5120x1440@240,0x1440,1,vrr,2" # bitdepth,10,cm,hdr,sdrbrightness,1.2,sdrsaturation,1.1
      "desc:${monitor4k},3840x2160@60,0x0,1.5"
      "desc:${monitor1440},2560x1440@60,2560x0,1"
    ];
    workspace = [
      # Main monitor (DP-2) - workspaces 1-3 for focused work (always visible)
      "1, monitor:desc:${ultrawide}, default:true, layoutopt:orientation:center, persistent:true"
      "2, monitor:desc:${ultrawide}, layoutopt:orientation:center, persistent:true"
      "3, monitor:desc:${ultrawide}, layoutopt:orientation:center, persistent:true"

      # Right 1440p - workspace 4 for communication (dwindle for multiple chats)
      "4, monitor:desc:${monitor1440}, default:true, persistent:true"

      # Left 4K - workspace 5 for media/reference
      "5, monitor:desc:${monitor4k}, default:true, persistent:true"
    ];
    exec-once = [
      "corectrl"
      "steam -silent -cef-disable-gpu"
    ];
  };

  programs = {
    # Edit Mode layout picked at login; the Deck has its own.
    wow.uiLayoutName = "Sane Default 32:9";
    herdr-hud = {
      enable = true;
      keybind = "Mod+Alt+H";
      herdrPackage = inputs.herdr.packages.${pkgs.stdenv.hostPlatform.system}.default;
    };

    # Experimental HDR fork (must match NixOS programs.niri.package)
    niri.package = pkgs.niri-hdr;
  };

  # niri owns startup. Disable Vesktop's direct-Electron autostart, which bypasses the wrapper.
  # Back up any existing unmanaged file before the first Home Manager switch.
  xdg = {
    configFile = {
      "autostart/vesktop.desktop".text = ''
        [Desktop Entry]
        Type=Application
        Name=Vesktop
        Exec=vesktop --start-minimized
        Hidden=true
      '';

      # niri-flake's schema has no `hdr` key. Sunshine's optional include comes
      # first so its active DP-3 profile shadows the generated DP-3 `off` block;
      # removing it restores that safe idle default. DP-2 remains in hdr.kdl.
      niri-config.source = lib.mkForce (
        pkgs.writeText "niri-config.kdl" (
          ''
            include "~/.config/niri/sunshine.kdl" optional=true

          ''
          + config.programs.niri.finalConfig
          + ''

            include "~/.config/niri/hdr.kdl" optional=true
          ''
        )
      );
    };

    desktopEntries.microsoft-edge-no-vpn = {
      name = "Microsoft Edge (No VPN)";
      genericName = "Web Browser";
      comment = "Run Flatpak Microsoft Edge outside Mullvad. Fully quit Edge first so this starts a fresh process.";
      exec = "/run/wrappers/bin/mullvad-exclude ${pkgs.flatpak}/bin/flatpak run com.microsoft.Edge %U";
      icon = "com.microsoft.Edge";
      terminal = false;
      categories = [
        "Network"
        "WebBrowser"
      ];
      settings.StartupWMClass = "microsoft-edge";
    };
  };

  home.activation = {
    # Plan 2026-08-19 Phase 9: re-check the Aragorn auto-deploy marker right
    # before HM writes, closing the gap between the NixOS and HM profile
    # activations. Absent marker → guard exits 0; manual `nh home switch` is
    # unaffected. The -x check tolerates a running system older than the
    # guard so manual switches never break mid-rollout.
    ammarsPcAutoDeployGuard = lib.hm.dag.entryBefore [ "writeBoundary" ] ''
      marker=/run/ammars-pc-auto-deploy
      guard=/run/current-system/sw/bin/ammars-pc-auto-deploy-guard
      expected=${lib.escapeShellArg autoDeployRevision}
      if [ -r "$marker" ] && [ "$(cat "$marker")" = "$expected" ] && [ -x "$guard" ]; then
        "$guard"
      fi
    '';

    # Seed the HDR fragment (auto) on every switch; hdr-on/hdr-off swap it live.
    niriHdrFragment = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run mkdir -p "$HOME/.config/niri"
      run install -m 0644 ${dp2Auto} "${hdrFragmentPath}"
    '';

    # Provision PI_WEB_TOKEN in ~/.config/pi-web/env (0700 dir, 0600 file).
    # The token is written straight to the file — never in the Nix store,
    # never echoed. See piWebEnvSetup above.
    piWebEnv = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run ${piWebEnvSetup}
    '';
  };

  # LAN-bound pi-web; reachable as https://pi.dimensiondoor.xyz via the k8s
  # Traefik edge (selectorless Service → 192.168.1.50:31415). See ADR-006.
  systemd.user.services.pi-web = {
    Unit.Description = "pi-web (Pi coding agent web UI)";
    Service = {
      ExecStart = toString piWebLaunch;
      EnvironmentFile = "-%h/.config/pi-web/env";
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install.WantedBy = [ "default.target" ];
  };

  # CDP (Chrome DevTools Protocol) on 127.0.0.1:9222. Loopback-only — CDP
  # grants full browser control (tabs, cookies, filesystem access). Profile
  # is separate from personal browser to limit blast radius.
  systemd.user.services.brave-agent = {
    Unit = {
      Description = "Brave Origin browser with remote debugging for MCP";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = "${pkgs.brave-origin}/bin/brave-origin --remote-debugging-address=127.0.0.1 --remote-debugging-port=9222 --user-data-dir=%h/.local/share/brave-agent --no-first-run --no-default-browser-check";
      Restart = "on-failure";
      RestartSec = 3;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # niri output/workspace layout (mirrors the hyprland monitor/workspace block above)
  programs.niri.settings = {
    outputs = {
      # NOTE: DP-2 (HDR ultrawide) is intentionally NOT here — it's defined in the
      # writable include ~/.config/niri/hdr.kdl (see dp2Fragment) for runtime HDR
      # toggling. Putting it here too would shadow that block (first-match wins).

      # Sunshine stream connector (fake EDID). Off until global_prep_cmd enables it.
      "DP-3" = {
        enable = false;
        mode = {
          width = 1280;
          height = 800;
        };
        scale = 1.0;
      };

      # Left 4K @ scale 1.5 → 2560x1440 logical footprint, top-left corner of the logical layout
      ${monitor4k} = {
        mode = {
          width = 3840;
          height = 2160;
          refresh = 60.0;
        };
        position = {
          x = 0;
          y = 0;
        };
        scale = 1.5;
      };

      # Right 1440p @ scale 1, placed to the right of the 4K
      ${monitor1440} = {
        mode = {
          width = 2560;
          height = 1440;
          refresh = 60.0;
        };
        position = {
          x = 2560;
          y = 0;
        };
        scale = 1.0;
      };
    };

    # Persistent workspaces pinned to monitors
    workspaces = {
      "main".open-on-output = ultrawide;
      "reading".open-on-output = ultrawide;
      "work".open-on-output = ultrawide;
      "chat".open-on-output = monitor1440;
      "media".open-on-output = monitor4k;
      "gaming".open-on-output = ultrawide;
    };
  };
}
