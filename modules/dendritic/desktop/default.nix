# Dendritic Desktop Aspect Module
# Compositor-agnostic desktop plumbing with Hyprland and niri compositor support.
# Both compositors can be enabled simultaneously — SDDM session picker selects which to launch.
_:
let
  scriptsDir = ./scripts;
in
{
  flake.aspects.desktop = {
    # ── NixOS class ──────────────────────────────────────────────────────
    nixos =
      {
        pkgs,
        pkgs-stable,
        lib,
        config,
        inputs,
        ...
      }:
      let
        cfg = config.desktop;
        anyDesktop = cfg.hyprland.enable || cfg.niri.enable;
      in
      {
        imports = [ inputs.niri.nixosModules.niri ];

        options.desktop = {
          hyprland.enable = lib.mkEnableOption "Hyprland compositor";
          niri.enable = lib.mkEnableOption "niri compositor";
        };

        config = lib.mkIf anyDesktop (
          lib.mkMerge [
            # ── Shared desktop plumbing ────────────────────────────────
            {
              programs = {
                dconf.enable = true;
                xwayland.enable = true;
              };

              xdg.portal = {
                enable = true;
                extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
              };

              # swaylock needs PAM to authenticate unlocks
              security.pam.services.swaylock = { };

              # xremap uinput/group setup
              hardware.uinput.enable = true;
              users.groups = {
                uinput.members = [ "ammar" ];
                input.members = [
                  "ammar"
                  "sddm"
                ];
              };

              environment.systemPackages =
                (with pkgs-stable; [
                  imagemagick
                  remmina
                  wl-clipboard
                  pavucontrol
                  libnotify
                  copyq
                  wlogout
                  grim
                  slurp
                  swappy
                  polkit_gnome
                  swaylock-effects
                  swayidle
                ])
                ++ [
                  pkgs.bibata-cursors
                  # Force light mode: the dark system theme turns blank cells dark,
                  # hiding spreadsheets' explicitly dark-colored text. GTK_THEME covers
                  # the UI; document colors follow the portal's prefer-dark unless
                  # LibreOffice's Appearance is set to Light (1).
                  (pkgs.symlinkJoin {
                    name = "libreoffice-light";
                    paths = [ pkgs-stable.libreoffice ];
                    buildInputs = [ pkgs.makeWrapper ];
                    postBuild =
                      let
                        # shortcut: seeds the setting only when unset and the profile exists
                        # (first-ever launch stays dark once); a manual choice in Options wins.
                        seedLightAppearance = pkgs.writeShellScript "libreoffice-seed-light" ''
                          xcu="''${XDG_CONFIG_HOME:-$HOME/.config}/libreoffice/4/user/registrymodifications.xcu"
                          if [ -f "$xcu" ] && ! ${pkgs.gnugrep}/bin/grep -q 'oor:name="ApplicationAppearance"' "$xcu"; then
                            ${pkgs.gnused}/bin/sed -i 's|</oor:items>|<item oor:path="/org.openoffice.Office.Common/Appearance"><prop oor:name="ApplicationAppearance" oor:op="fuse"><value>1</value></prop></item>\n</oor:items>|' "$xcu"
                          fi
                        '';
                      in
                      ''
                        for f in $out/bin/*; do
                          wrapProgram "$f" --set GTK_THEME Adwaita:light --run ${seedLightAppearance}
                        done
                      '';
                  })
                ];

              services = {
                libinput.enable = true;

                displayManager.sddm = {
                  enable = true;
                  # SDDM's built-in Wayland compositor (weston) has broken
                  # touchpad support — the trackpad doesn't register at all.
                  # X11 works fine; desktop sessions (Hyprland/niri) still
                  # run on Wayland. See sddm/sddm#1748.
                  wayland.enable = false;
                  settings.Theme = {
                    CursorTheme = "Bibata-Modern-Classic";
                    CursorSize = 24;
                  };
                };

                xserver = {
                  enable = true;
                  xkb.layout = "us";
                };

                pipewire = {
                  enable = true;
                  wireplumber.enable = true;
                  alsa = {
                    enable = true;
                    support32Bit = true;
                  };
                  pulse.enable = true;
                };

                printing.enable = true;

                avahi = {
                  enable = true;
                  nssmdns4 = true;
                  openFirewall = true;
                };

                upower.enable = true;
                flatpak.enable = true;
                dbus.enable = true;
                gvfs.enable = true;
              };
            }

            # ── Hyprland NixOS ─────────────────────────────────────────
            (lib.mkIf cfg.hyprland.enable {
              programs = {
                hyprland.enable = true;
                hyprland.package = pkgs.hyprland;
              };

              xdg.portal = {
                extraPortals = [ pkgs.xdg-desktop-portal-hyprland ];
                config = {
                  common.default = [
                    "hyprland"
                    "gtk"
                  ];
                  hyprland.default = [
                    "hyprland"
                    "gtk"
                  ];
                };
              };

              nix.settings = {
                trusted-substituters = [ "https://hyprland.cachix.org" ];
                trusted-public-keys = [
                  "hyprland.cachix.org-1:a7pgxzMz7+chwVL3/pzj6jIBMioiJM7ypFP8PwtkuGc="
                ];
              };

              environment.systemPackages = with pkgs-stable; [
                hyprpicker
                nwg-displays
                wlr-randr
              ];
            })

            # ── niri NixOS ─────────────────────────────────────────────
            (lib.mkIf cfg.niri.enable {
              programs.niri.enable = true;

              # Override to nixpkgs niri (26.04+) which includes the
              # wl_display_set_default_max_buffer_size fix for Wayland
              # buffer overflow crashes (niri#1989).
              programs.niri.package = lib.mkDefault pkgs.niri;

              xdg.portal.config = {
                niri.default = [
                  "gtk"
                  "gnome"
                ];
              };

              # Ensure the gnome portal backend starts with the session.
              # It's D-Bus activated but can fail to auto-start on niri,
              # breaking screen sharing in browsers and other apps.
              systemd.user.units."xdg-desktop-portal-gnome.service" = {
                wantedBy = [ "graphical-session.target" ];
              };

              # The user nix profile may only contain hyprland.portal,
              # causing xdg-desktop-portal to fail discovering gnome.portal
              # (needed for ScreenCast). Force the system portal directory
              # which has all portal backends.
              systemd.user.services.xdg-desktop-portal.environment = lib.mkForce {
                NIX_XDG_DESKTOP_PORTAL_DIR = "/run/current-system/sw/share/xdg-desktop-portal/portals";
              };

              environment.systemPackages = [ pkgs.xdg-desktop-portal-gnome ];
            })
          ]
        );
      };

    # ── Home Manager class ─────────────────────────────────────────────
    homeManager =
      {
        pkgs,
        lib,
        config,
        inputs,
        ...
      }:
      let
        cfg = config.desktop;
        anyDesktop = cfg.hyprland.enable || cfg.niri.enable;

        # Shared waybar module configs (used by both hyprlandBar and niriBar)
        waybarSharedModules = {
          "idle_inhibitor" = {
            format = "{icon}";
            format-icons = {
              activated = "";
              deactivated = "";
            };
          };
          clock = {
            format = "{:%H:%M  %a %d %b}";
            tooltip-format = "<big>{:%Y %B}</big>\n<tt><small>{calendar}</small></tt>";
            format-alt = "{:%Y-%m-%d %H:%M}";
          };
          cpu = {
            format = "{usage}% ";
            tooltip = false;
          };
          memory = {
            format = "{}% ";
          };
          temperature = {
            critical-threshold = 80;
            format = "{temperatureC}°C {icon}";
            format-icons = [
              ""
              ""
              ""
            ];
          };
          backlight = {
            format = "{percent}% {icon}";
            format-icons = [
              ""
              ""
              ""
              ""
              ""
              ""
              ""
              ""
              ""
            ];
          };
          battery = {
            states = {
              warning = 30;
              critical = 15;
            };
            format = "{capacity}% {icon}";
            format-charging = "{capacity}% ";
            format-plugged = "{capacity}% ";
            format-alt = "{time} {icon}";
            format-icons = [
              ""
              ""
              ""
              ""
              ""
            ];
          };
          "battery#bat2" = {
            bat = "BAT2";
          };
          pulseaudio = {
            format = "{volume}% {icon} {format_source}";
            format-bluetooth = "{volume}% {icon} {format_source}";
            format-bluetooth-muted = " {icon} {format_source}";
            format-muted = " {format_source}";
            format-source = "{volume}% ";
            format-source-muted = "";
            format-icons = {
              headphone = "";
              hands-free = "";
              headset = "";
              phone = "";
              portable = "";
              car = "";
              default = [
                ""
                ""
                ""
              ];
            };
            on-click = "pavucontrol";
          };
          tray = {
            spacing = 10;
          };
          "custom/media" = {
            format = "{icon} {}";
            return-type = "json";
            max-length = 40;
            format-icons = {
              spotify = "";
              default = "🎜";
            };
            escape = true;
            exec = "$HOME/.config/waybar/mediaplayer.py 2> /dev/null";
          };
          "custom/notification" = {
            tooltip = false;
            format = "{} {icon}";
            format-icons = {
              notification = "<span foreground='red'><sup></sup></span>";
              none = "";
              dnd-notification = "<span foreground='red'><sup></sup></span>";
              dnd-none = "";
              inhibited-notification = "<span foreground='red'><sup></sup></span>";
              inhibited-none = "";
              dnd-inhibited-notification = "<span foreground='red'><sup></sup></span>";
              dnd-inhibited-none = "";
            };
            return-type = "json";
            exec-if = "which swaync-client";
            exec = "swaync-client -swb";
            on-click = "swaync-client -t -sw";
            on-click-right = "swaync-client -d -sw";
            escape = true;
          };
        };
      in
      {
        imports = [
          inputs.stylix.homeModules.stylix
          inputs.niri.homeModules.niri
        ];

        options.desktop = {
          hyprland = {
            enable = lib.mkEnableOption "Hyprland compositor";
            persistentWorkspaces = lib.mkOption {
              type = lib.types.attrsOf (lib.types.listOf lib.types.int);
              default = { };
              example = {
                "DP-2" = [
                  1
                  2
                  3
                ];
                "HDMI-A-1" = [ 4 ];
              };
              description = ''
                Waybar persistent workspaces pinned to specific Hyprland monitors.
                Keys are monitor names; values are workspace numbers that should
                always be visible on that monitor.
              '';
            };
          };
          niri = {
            enable = lib.mkEnableOption "niri compositor";

            screenProfile = lib.mkOption {
              type = lib.types.enum [
                "ultrawide"
                "standard"
              ];
              default = "standard";
              description = ''
                Screen width profile for niri column sizing.
                "ultrawide" tunes proportions for 32:9 displays (5120 px+).
                "standard" tunes proportions for 16:9 displays (~1920 px).
              '';
            };
          };

          startupApps = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [
              "copyq"
              "swaync"
              "signal-desktop --start-in-tray"
              "element-desktop --hidden"
              "claude-desktop"
              "pear-desktop"
              "vesktop"
              "steam -silent"
            ];
            description = "Apps to launch on compositor startup";
          };

          wallpaper = {
            enable = lib.mkEnableOption "wallpaper";
            path = lib.mkOption {
              type = lib.types.path;
              default = ../../../hosts/_profiles/workstation/wallpapers/revachol.jpg;
              description = "Path to the wallpaper image";
            };
            mode = lib.mkOption {
              type = lib.types.enum [
                "fill"
                "fit"
                "center"
                "stretch"
                "tile"
              ];
              default = "fill";
              description = "Wallpaper display mode";
            };
          };
        };

        config = lib.mkIf anyDesktop (
          lib.mkMerge [
            # ── Shared HM config ─────────────────────────────────────
            {
              # Remote activation (deploy-rs) has no session bus, so dconfSettings spawns
              # a private one; GIO then starts gvfsd-fuse, which outlives it and keeps
              # the SSH session (and the deploy) open forever.
              home.activation.dconfLocalVfs = lib.hm.dag.entryBefore [ "dconfSettings" ] ''
                [[ -v DBUS_SESSION_BUS_ADDRESS ]] || export GIO_USE_VFS=local
              '';

              stylix = {
                enable = true;
                base16Scheme = "${pkgs.base16-schemes}/share/themes/gruvbox-material-dark-soft.yaml";
                cursor = {
                  name = "Bibata-Modern-Classic";
                  package = pkgs.bibata-cursors;
                  size = 24;
                };
                polarity = "dark";
                icons = {
                  enable = true;
                  package = pkgs.papirus-icon-theme;
                  dark = "Papirus-Dark";
                  light = "Papirus-Light";
                };
                # Wallpaper feeds wpaperd + hyprlock/swaylock lock-screen targets.
                # base16Scheme stays pinned above, so image never triggers palette regen.
                image = lib.mkIf cfg.wallpaper.enable cfg.wallpaper.path;
                imageScalingMode = lib.mkIf cfg.wallpaper.enable cfg.wallpaper.mode;
                targets = {
                  foot.enable = false;
                  waybar.enable = false;
                };
              };

              # wpaperd: daemon, subscribes to output events, systemd After=wayland.target
              # + Restart=always — fixes the multi-monitor/VRR race that killed bare swaybg.
              services.wpaperd.enable = lib.mkIf cfg.wallpaper.enable true;

              home = {
                packages = [ pkgs.swaynotificationcenter ];

                file = {
                  ".config/swaync/config.json".source = ./swaync/config.json;
                  ".config/swaync/style.css".source = ./swaync/style.css;
                };

                sessionVariables = {
                  NIXOS_OZONE_WL = "1";
                };
              };

              programs = {
                fuzzel = {
                  enable = true;
                  settings = {
                    key-bindings = {
                      delete-line-forward = "none";
                      next = "Control+j";
                      prev = "Control+k";
                    };
                  };
                };

                waybar = {
                  enable = true;
                  systemd.enable = false;
                  style = ./waybar/style.css;
                };

                swaylock = {
                  enable = true;
                  package = pkgs.swaylock-effects;
                  settings = {
                    indicator-idle-visible = false;
                    show-failed-attempts = true;
                    clock = true;
                    screenshots = true;
                    effect-blur = "7x5";
                    effect-vignette = "0.5:0.5";
                  };
                };
              };

              # Re-run weekday-work-edge.sh on resume. mullvad-exclude
              # bypasses the tunnel but NOT the kill switch: after resume
              # mullvad-daemon enters a ~3s "Blocked. Allowing LAN." state
              # while the tunnel re-handshakes (visible in
              # journalctl -u mullvad-daemon as `firewall: Blocked` → `Blocked.
              # Allowing LAN. Allowing endpoint: ...` → `Connected` over
              # wg0-mullvad). Edge's existing sockets die in that window and
              # Chromium's WebSocket reconnect for Teams/Outlook is unreliable
              # enough that the user sees "no connection" until restart.
              # Respawning Edge is cheaper than fighting the reconnect — and
              # the script's day-of-week + hour checks stay no-ops on
              # weekends and after 5pm. Applies to both Hyprland and niri;
              # the script dispatches to the active compositor.
              systemd.user.services.work-edge-resume = {
                Unit = {
                  Description = "Relaunch Edge on resume (mullvad-exclude kill-switch window)";
                  After = [
                    "suspend.target"
                    "hybrid-suspend.target"
                    "hibernate.target"
                  ];
                };
                Service = {
                  Type = "oneshot";
                  ExecStart = "${pkgs.bash}/bin/bash ${scriptsDir}/weekday-work-edge.sh";
                };
                Install.WantedBy = [
                  "suspend.target"
                  "hybrid-suspend.target"
                  "hibernate.target"
                ];
              };
            }

            # ── Hyprland HM ─────────────────────────────────────────
            (lib.mkIf cfg.hyprland.enable (
              let
                hyprlandBarSettings = waybarSharedModules // {
                  layer = "top";
                  height = 30;
                  spacing = 4;
                  modules-left = [
                    "hyprland/workspaces"
                    "hyprland/mode"
                    "hyprland/scratchpad"
                    "custom/media"
                    "hyprland/window"
                  ];
                  modules-center = [
                    "clock"
                    "custom/notification"
                  ];
                  modules-right = [
                    "idle_inhibitor"
                    "pulseaudio"
                    "cpu"
                    "memory"
                    "temperature"
                    "backlight"
                    "battery"
                    "tray"
                  ];
                  "hyprland/workspaces" = {
                    disable-scroll = true;
                    all-outputs = false;
                    warp-on-scroll = false;
                    persistent-workspaces = cfg.hyprland.persistentWorkspaces;
                    format = "{icon}";
                    format-icons = {
                      "1" = "1";
                      "2" = "2";
                      "3" = "3";
                      "4" = "4 󰙯";
                      "5" = "5 󰕧";
                    };
                    active-only = false;
                    show-special = false;
                    format-window-separator = " ";
                    window-rewrite-default = "";
                    window-rewrite = {
                      "title<.*youtube.*>" = "";
                      "class<firefox>" = "";
                      "class<kitty>" = "";
                      "class<foot>" = "";
                      "class<Alacritty>" = "";
                      "class<code>" = "󰨞";
                      "class<Code>" = "󰨞";
                      "class<emacs>" = "";
                      "class<Emacs>" = "";
                      "title<.*vim.*>" = "";
                      "class<discord>" = "󰙯";
                      "class<signal>" = "";
                      "class<Signal>" = "";
                      "class<element>" = "󰭻";
                      "class<Element>" = "󰭻";
                      "class<webcord>" = "󰙯";
                      "class<WebCord>" = "󰙯";
                      "class<claude-desktop>" = "󰚩";
                      "class<pear-desktop>" = "";
                      "class<spotify>" = "";
                      "class<Spotify>" = "";
                      "class<steam>" = "";
                      "class<pavucontrol>" = "󰕾";
                      "class<Slack>" = "󰒱";
                      "class<obsidian>" = "󰇈";
                      "class<Obsidian>" = "󰇈";
                    };
                  };
                  "hyprland/mode" = {
                    format = "<span style=\"italic\">{}</span>";
                  };
                  "hyprland/scratchpad" = {
                    format = "{icon} {count}";
                    show-empty = false;
                    format-icons = [
                      ""
                      ""
                    ];
                    tooltip = true;
                    tooltip-format = "{app}: {title}";
                  };
                };
                hyprlandBarFile = pkgs.writeText "waybar-hyprland-config.json" (
                  builtins.toJSON hyprlandBarSettings
                );
              in
              {
                home.activation.reloadHyprland = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
                  if [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
                    hyprctl reload
                  fi
                '';

                wayland.windowManager.hyprland = {
                  enable = true;
                  package = pkgs.hyprland;
                  settings = {
                    "$mainMod" = "SUPER";

                    exec = [ "${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1" ];

                    exec-once = cfg.startupApps ++ [
                      "${pkgs.bash}/bin/bash ${scriptsDir}/weekday-work-edge.sh"
                      "dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP"
                      # Idle management: lock after 10 min, DPMS-off 1s later, DPMS-on on resume, suspend 30 min after lock
                      "swayidle -w timeout 600 'swaylock -f' timeout 601 'hyprctl dispatch dpms off' resume 'hyprctl dispatch dpms on' timeout 1800 'systemctl suspend' before-sleep 'swaylock -f'"
                    ];

                    general = {
                      gaps_in = 5;
                      gaps_out = 20;
                      border_size = 2;
                      "col.active_border" = lib.mkForce (
                        with config.lib.stylix.colors; "rgba(${base09}ee) rgba(${base0A}ee) 45deg"
                      );
                      allow_tearing = false;
                      layout = "dwindle";
                    };

                    input = {
                      kb_layout = "us";
                      follow_mouse = 1;
                      touchpad = {
                        natural_scroll = false;
                      };
                      sensitivity = 0;
                    };

                    decoration = {
                      rounding = 10;
                      blur = {
                        enabled = true;
                        size = 3;
                        passes = 1;
                        vibrancy = 0.1696;
                      };
                      shadow = {
                        enabled = true;
                        range = 4;
                        render_power = 3;
                      };
                    };

                    animations = {
                      enabled = true;
                      bezier = "myBezier, 0.05, 0.9, 0.1, 1.05";
                      animation = [
                        "windows, 1, 7, myBezier"
                        "windowsOut, 1, 7, default, popin 80%"
                        "border, 1, 10, default"
                        "borderangle, 1, 8, default"
                        "fade, 1, 7, default"
                        "workspaces, 1, 6, default"
                      ];
                    };

                    dwindle = {
                      pseudotile = true;
                      preserve_split = true;
                    };

                    master = {
                      new_on_top = false;
                      orientation = "center";
                    };

                    misc = {
                      force_default_wallpaper = 0;
                    };

                    windowrule = [
                      "suppress_event maximize, match:class .*"
                      "stay_focused on, match:title ^()$, match:class ^(steam)$"
                      "min_size 1 1, match:title ^()$, match:class ^(steam)$"
                      "float on, match:class copyq"
                      "float on, match:class pavucontrol"
                    ];

                    bind = [
                      # Terminal & apps
                      "$mainMod, Q, exec, foot"
                      "$mainMod SHIFT, Q, exec, foot zellij"
                      "$mainMod, E, exec, emacsclient -c"
                      "$mainMod, B, exec, claude-desktop"
                      "$mainMod, R, exec, fuzzel"
                      "$mainMod, F, exec, brave-origin"
                      "$mainMod SHIFT, F, exec, mullvad-browser"
                      "$mainMod ALT, F, exec, tor-browser"

                      # Window management
                      "$mainMod, C, killactive,"
                      "$mainMod, V, togglefloating,"
                      "$mainMod, P, pseudo,"
                      "$mainMod, I, togglesplit,"
                      "$mainMod, W, layoutmsg, swapwithmaster"
                      "$mainMod, N, exec, swaync-client -t -sw"

                      # Layout switching
                      "SUPER, Y, exec, hyprctl keyword general:layout \"dwindle\""
                      "SUPERSHIFT, Y, exec, hyprctl keyword general:layout \"master\""

                      # Focus movement (vim keys)
                      "$mainMod, H, movefocus, l"
                      "$mainMod, L, movefocus, r"
                      "$mainMod, K, movefocus, u"
                      "$mainMod, J, movefocus, d"

                      # Focus movement (arrow keys)
                      "$mainMod, left, movefocus, l"
                      "$mainMod, right, movefocus, r"
                      "$mainMod, up, movefocus, u"
                      "$mainMod, down, movefocus, d"

                      # Move windows
                      "$mainMod CTRL, H, movewindow, l"
                      "$mainMod CTRL, L, movewindow, r"
                      "$mainMod CTRL, K, movewindow, u"
                      "$mainMod CTRL, J, movewindow, d"
                      "$mainMod CTRL, I, togglesplit"
                      "$mainMod CTRL, N, swapnext"
                      "$mainMod CTRL, P, swapnext, prev"

                      # Switch workspaces
                      "$mainMod, 1, workspace, 1"
                      "$mainMod, 2, workspace, 2"
                      "$mainMod, 3, workspace, 3"
                      "$mainMod, 4, workspace, 4"
                      "$mainMod, 5, workspace, 5"
                      "$mainMod, 6, workspace, 6"
                      "$mainMod, 7, workspace, 7"
                      "$mainMod, 8, workspace, 8"
                      "$mainMod, 9, workspace, 9"

                      # Move window to workspace
                      "$mainMod SHIFT, 1, movetoworkspace, 1"
                      "$mainMod SHIFT, 2, movetoworkspace, 2"
                      "$mainMod SHIFT, 3, movetoworkspace, 3"
                      "$mainMod SHIFT, 4, movetoworkspace, 4"
                      "$mainMod SHIFT, 5, movetoworkspace, 5"
                      "$mainMod SHIFT, 6, movetoworkspace, 6"
                      "$mainMod SHIFT, 7, movetoworkspace, 7"
                      "$mainMod SHIFT, 8, movetoworkspace, 8"
                      "$mainMod SHIFT, 9, movetoworkspace, 9"
                      "$mainMod SHIFT, 0, movetoworkspace, 10"

                      # Move window silently to workspace
                      "$mainMod ALT, 1, movetoworkspacesilent, 1"
                      "$mainMod ALT, 2, movetoworkspacesilent, 2"
                      "$mainMod ALT, 3, movetoworkspacesilent, 3"
                      "$mainMod ALT, 4, movetoworkspacesilent, 4"
                      "$mainMod ALT, 5, movetoworkspacesilent, 5"
                      "$mainMod ALT, 6, movetoworkspacesilent, 6"
                      "$mainMod ALT, 7, movetoworkspacesilent, 7"
                      "$mainMod ALT, 8, movetoworkspacesilent, 8"
                      "$mainMod ALT, 9, movetoworkspacesilent, 9"
                      "$mainMod ALT, 0, movetoworkspacesilent, 10"

                      # Navigate workspaces
                      "$mainMod SHIFT, H, workspace, e-1"
                      "$mainMod SHIFT, L, workspace, e+1"
                      "$mainMod, Tab, workspace, previous"

                      # Scratchpad
                      "$mainMod, S, togglespecialworkspace, magic"
                      "$mainMod SHIFT, S, movetoworkspace, special:magic"

                      # Scroll through workspaces
                      "$mainMod, mouse_down, workspace, e+1"
                      "$mainMod, mouse_up, workspace, e-1"

                      # Screenshots
                      ", Print, exec, grim -g \"$(slurp)\" - | convert - -shave 1x1 PNG:- | wl-copy"
                      "ctrl, Print, exec, grim - | convert - -shave 1x1 PNG:- | wl-copy"
                      "$mainMod, Print, exec, wl-paste | swappy -f -"

                      # Whisper dictation
                      "$mainMod, D, exec, bash ${scriptsDir}/whisper-toggle.sh"

                      # Media controls
                      "$mainMod, space, exec, playerctl play-pause"
                      "$mainMod, bracketright, exec, playerctl next"
                      "$mainMod, bracketleft, exec, playerctl previous"

                      # Volume controls
                      "$mainMod, equal, exec, wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%+"
                      "$mainMod, minus, exec, wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"
                      "$mainMod, 0, exec, wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"

                      # Audio device switcher
                      "$mainMod, A, exec, bash ${scriptsDir}/audio-switch.sh"

                      # Window switcher
                      "$mainMod, O, exec, bash ${scriptsDir}/window-switcher.sh"

                      # Git project switcher
                      "$mainMod, G, exec, bash ${scriptsDir}/git-project-switcher.sh"
                    ];

                    bindm = [
                      "$mainMod, mouse:272, movewindow"
                      "$mainMod, mouse:273, resizewindow"
                    ];
                  };
                };

                systemd.user.services.waybar-hyprland = {
                  Unit = {
                    Description = "Waybar (Hyprland profile)";
                    Documentation = "https://github.com/Alexays/Waybar/wiki";
                    PartOf = [ "graphical-session.target" ];
                    After = [ "graphical-session.target" ];
                    ConditionEnvironment = "XDG_CURRENT_DESKTOP=Hyprland";
                  };
                  Service = {
                    ExecStart = "${pkgs.waybar}/bin/waybar -c ${hyprlandBarFile}";
                    ExecReload = "${pkgs.coreutils}/bin/kill -SIGUSR2 $MAINPID";
                    Restart = "on-failure";
                    RestartSec = 3;
                    KillMode = "mixed";
                  };
                  Install.WantedBy = [ "graphical-session.target" ];
                };

              }
            ))

            # ── niri HM ─────────────────────────────────────────────
            (lib.mkIf cfg.niri.enable (
              let
                # Profile-tuned column proportions. Each host selects
                # its profile via desktop.niri.screenProfile.
                profileWidths = {
                  ultrawide = {
                    terminal = 1.0 / 4.0;
                    editor = 1.0 / 2.0;
                    browser = 1.0 / 2.0;
                    presets = [
                      { proportion = 1.0 / 4.0; }
                      { proportion = 1.0 / 3.0; }
                      { proportion = 1.0 / 2.0; }
                      { proportion = 2.0 / 3.0; }
                      { proportion = 3.0 / 4.0; }
                    ];
                  };
                  standard = {
                    terminal = 1.0 / 2.0;
                    editor = 1.0 / 2.0;
                    browser = 1.0 / 2.0;
                    presets = [
                      { proportion = 1.0 / 3.0; }
                      { proportion = 1.0 / 2.0; }
                      { proportion = 2.0 / 3.0; }
                    ];
                  };
                };
                widths = profileWidths.${cfg.niri.screenProfile};

                niriBarSettings = waybarSharedModules // {
                  layer = "top";
                  height = 30;
                  spacing = 4;
                  modules-left = [
                    "niri/workspaces"
                    "custom/media"
                    "niri/window"
                  ];
                  modules-center = [
                    "clock"
                    "custom/notification"
                  ];
                  modules-right = [
                    "idle_inhibitor"
                    "pulseaudio"
                    "cpu"
                    "memory"
                    "temperature"
                    "backlight"
                    "battery"
                    "tray"
                  ];
                };
                niriBarFile = pkgs.writeText "waybar-niri-config.json" (builtins.toJSON niriBarSettings);

                # Shared spawn argument lists so hardware media/brightness keys
                # and their Mod+F-row keyboard aliases stay in lockstep.
                # Mod+Shift+F1/F2/F3 use focusedAppAudio below (per-PID, no
                # global fallback) instead of these sink-wide binds.
                volumeUp = [
                  "wpctl"
                  "set-volume"
                  "@DEFAULT_AUDIO_SINK@"
                  "5%+"
                ];
                volumeDown = [
                  "wpctl"
                  "set-volume"
                  "@DEFAULT_AUDIO_SINK@"
                  "5%-"
                ];
                volumeMute = [
                  "wpctl"
                  "set-mute"
                  "@DEFAULT_AUDIO_SINK@"
                  "toggle"
                ];
                # Focused-window stream volume: pw-dump once. Match native apps
                # by /proc PPid ancestry to the niri window PID. Flatpak/XWayland
                # often cannot; fall back to normalized app_id vs stream
                # application.name / icon-name / process.binary. One wpctl --pid
                # per unique audio PID. No @DEFAULT_AUDIO_SINK@ fallback.
                focusedAppAudio = pkgs.writeShellScriptBin "niri-focused-app-audio" ''
                  set -euo pipefail
                  win="$(${lib.getExe config.programs.niri.package} msg -j focused-window)"
                  focused="$(${lib.getExe pkgs.jq} -r '.pid // empty' <<<"$win")"
                  app_id="$(${lib.getExe pkgs.jq} -r '.app_id // empty' <<<"$win")"
                  if [ -z "$focused" ]; then
                    exit 1
                  fi
                  case "$1" in
                    mute)
                      op=set-mute
                      arg=toggle
                      ;;
                    down)
                      op=set-volume
                      arg=5%-
                      ;;
                    up)
                      op=set-volume
                      arg=5%+
                      ;;
                    *)
                      exit 1
                      ;;
                  esac
                  # Lines: "<audio_pid> <id_match:0|1>", unique by pid.
                  candidates="$(${pkgs.pipewire}/bin/pw-dump | ${lib.getExe pkgs.jq} -r --arg app "$app_id" '
                    def norm: ascii_downcase | gsub("[^a-z0-9]"; "");
                    ($app | norm) as $fa |
                    [.[]
                      | select(.info.props["media.class"] == "Stream/Output/Audio")
                      | .info.props as $p
                      | ($p["application.process.id"] // empty) as $pid
                      | select($pid != null and $pid != "")
                      | {
                          pid: $pid,
                          id_match: (
                            $fa != "" and (
                              [
                                ($p["application.name"] // ""),
                                ($p["application.icon-name"] // ""),
                                ($p["application.process.binary"] // "")
                              ] | map(norm) | any(. == $fa)
                            )
                          )
                        }
                    ] | unique_by(.pid)[] | "\(.pid) \(if .id_match then 1 else 0 end)"
                  ')"
                  ok=0
                  while read -r audio_pid id_match; do
                    [ -n "$audio_pid" ] || continue
                    match=0
                    cur="$audio_pid"
                    while [ -n "$cur" ] && [ "$cur" -gt 1 ]; do
                      if [ "$cur" -eq "$focused" ]; then
                        match=1
                        break
                      fi
                      ppid=""
                      if [ -r "/proc/$cur/status" ]; then
                        while IFS= read -r line; do
                          case "$line" in
                            PPid:*)
                              ppid="''${line##*[[:space:]]}"
                              break
                              ;;
                          esac
                        done < "/proc/$cur/status"
                      fi
                      if [ -z "$ppid" ] || [ "$ppid" = "$cur" ]; then
                        break
                      fi
                      cur="$ppid"
                    done
                    if [ "$match" != 1 ] && [ "$id_match" = 1 ]; then
                      match=1
                    fi
                    if [ "$match" -eq 1 ]; then
                      if ${pkgs.wireplumber}/bin/wpctl "$op" --pid "$audio_pid" "$arg"; then
                        ok=1
                      fi
                    fi
                  done <<<"$candidates"
                  [ "$ok" -eq 1 ]
                '';
                micMute = [
                  "wpctl"
                  "set-mute"
                  "@DEFAULT_AUDIO_SOURCE@"
                  "toggle"
                ];
                brightnessUp = [
                  "brightnessctl"
                  "set"
                  "+10%"
                ];
                brightnessDown = [
                  "brightnessctl"
                  "set"
                  "10%-"
                ];
                playPause = [
                  "playerctl"
                  "play-pause"
                ];
                playerNext = [
                  "playerctl"
                  "next"
                ];
                playerPrev = [
                  "playerctl"
                  "previous"
                ];
              in
              {
                programs.niri.package = lib.mkDefault pkgs.niri;
                programs.niri.settings = {
                  input = {
                    keyboard.xkb.layout = "us";
                    focus-follows-mouse = {
                      enable = true;
                      max-scroll-amount = "0%";
                    };
                    touchpad = {
                      tap = true;
                      natural-scroll = false;
                    };
                  };

                  layout = {
                    gaps = 20;
                    border = {
                      width = 2;
                    };
                    # On the 32:9 ultrawide, a lone column otherwise
                    # slams to the left edge. Auto-center it instead.
                    always-center-single-column = true;
                    # Mod+D cycles through these. The profile selects
                    # proportions tuned for the host's screen width.
                    preset-column-widths = widths.presets;
                    # Tab indicator for Mod+W tabbed columns. Drawn inside
                    # the column (so it's never clipped by the screen edge)
                    # as a full-height 8px bar on the left.
                    tab-indicator = {
                      width = 8;
                      gap = 2;
                      place-within-column = true;
                      length.total-proportion = 1.0;
                      hide-when-single-tab = true;
                    };
                  };

                  # Named workspaces. Must be declared here for
                  # window-rules `open-on-workspace` matches to route
                  # windows; undeclared names are silently ignored.
                  workspaces = {
                    "chat" = { };
                    "work" = { };
                    "gaming" = { };
                    "reading" = { };
                  };

                  # XWayland support for X11-only apps like Steam.
                  # niri itself is pure Wayland; xwayland-satellite provides
                  # a rootless X server and niri spawns it on startup.
                  xwayland-satellite = {
                    enable = true;
                    path = lib.getExe pkgs.xwayland-satellite;
                  };

                  window-rules = [
                    # Terminal: narrow sidekick width
                    {
                      matches = [ { app-id = "^foot$"; } ];
                      default-column-width.proportion = widths.terminal;
                    }
                    # Editor: main workhorse, half the screen
                    {
                      matches = [ { app-id = "^emacs$"; } ];
                      default-column-width.proportion = widths.editor;
                    }
                    # Browsers: half-width for comfortable reading
                    {
                      matches = [
                        { app-id = "^brave-origin-nightly$"; }
                        { app-id = "(?i)mullvad.browser"; }
                        { app-id = "(?i)tor.browser"; }
                      ];
                      default-column-width.proportion = widths.browser;
                    }
                    # Chat apps: always land on the chat workspace
                    {
                      matches = [
                        { app-id = "(?i)^signal$"; }
                        { app-id = "(?i)^element$"; }
                        { app-id = "(?i)^vesktop$"; }
                      ];
                      open-on-workspace = "chat";
                    }

                    # copyq popup should float, not tile
                    {
                      matches = [ { app-id = "(?i)copyq"; } ];
                      open-floating = true;
                    }
                    # Steam: route to gaming workspace, engage VRR
                    {
                      matches = [ { app-id = "^steam$"; } ];
                      open-on-workspace = "gaming";
                      variable-refresh-rate = true;
                    }
                    # Steam notification toasts otherwise center on the
                    # 32:9 ultrawide. Float them to the bottom-right.
                    {
                      matches = [
                        {
                          app-id = "^steam$";
                          title = "^notificationtoasts_\\d+_desktop$";
                        }
                      ];
                      open-floating = true;
                      default-floating-position = {
                        x = 10;
                        y = 10;
                        relative-to = "bottom-right";
                      };
                    }
                    # gamescope: fullscreen on the gaming output with adaptive sync.
                    {
                      matches = [ { app-id = "^gamescope$"; } ];
                      open-fullscreen = true;
                      variable-refresh-rate = true;
                    }
                    # Work browser (Edge via flatpak): route to work workspace.
                    # niri sees the flatpak app-id as "Microsoft-edge", not
                    # "com.microsoft.Edge".
                    {
                      matches = [ { app-id = "^Microsoft-edge$"; } ];
                      open-on-workspace = "work";
                      default-column-width.proportion = widths.browser;
                    }
                  ];

                  spawn-at-startup =
                    (map (app: {
                      command = [
                        "bash"
                        "-c"
                        app
                      ];
                    }) cfg.startupApps)

                    ++ [
                      {
                        command = [
                          "${pkgs.bash}/bin/bash"
                          "${scriptsDir}/weekday-work-edge.sh"
                        ];
                      }

                      # Idle management: lock after 10 min, DPMS-off 1s later, suspend 30 min after lock
                      {
                        command = [
                          "swayidle"
                          "-w"
                          "timeout"
                          "600"
                          "swaylock -f"
                          "timeout"
                          "601"
                          "niri msg action power-off-monitors"
                          "timeout"
                          "1800"
                          "systemctl suspend"
                          "before-sleep"
                          "swaylock -f"
                        ];
                      }
                    ];

                  binds = {
                    # ─── Group: Launchers & apps ─────────────────────────────
                    # Mod+Q for terminal matches Hyprland muscle memory;
                    # diverges from niri upstream (which uses Mod+Q for close).
                    "Mod+Q".action.spawn = "foot";
                    "Mod+Shift+Q".action.spawn = [
                      "foot"
                      "zellij"
                    ];
                    "Mod+E".action.spawn = [
                      "emacsclient"
                      "-c"
                    ];
                    "Mod+R".action.spawn = "fuzzel"; # matches Hyprland
                    "Mod+D".action.switch-preset-column-width = [ ]; # swapped from Mod+R
                    "Mod+Shift+D".action.spawn = [
                      "bash"
                      "${scriptsDir}/whisper-toggle.sh"
                    ];
                    "Mod+A".action.spawn = [
                      "bash"
                      "${scriptsDir}/audio-switch.sh"
                    ];
                    "Mod+G".action.spawn = [
                      "bash"
                      "${scriptsDir}/git-project-switcher.sh"
                    ];

                    # ─── Group: Window management (matches Hyprland) ─────────
                    "Mod+C".action.close-window = [ ];
                    "Mod+V".action.toggle-window-floating = [ ];
                    "Mod+Shift+V".action.switch-focus-between-floating-and-tiling = [ ];

                    "Mod+F".action.spawn = "brave-origin"; # matches Hyprland
                    "Mod+Shift+F".action.spawn = "mullvad-browser";
                    "Mod+Alt+F".action.spawn = "tor-browser";
                    "Mod+B".action.maximize-column = [ ]; # swapped from Mod+F
                    "Mod+Shift+B".action.fullscreen-window = [ ]; # swapped from Mod+Shift+F

                    # ─── Group: niri-native column/tiling operations ─────────
                    "Mod+Ctrl+F".action.expand-column-to-available-width = [ ];
                    "Mod+Shift+C".action.center-column = [ ];
                    "Mod+Shift+R".action.switch-preset-window-height = [ ];
                    "Mod+Ctrl+R".action.reset-window-height = [ ];
                    "Mod+W".action.toggle-column-tabbed-display = [ ];
                    "Mod+O".action.toggle-overview = [ ];
                    "Mod+Equal".action.set-column-width = "+10%";
                    "Mod+Minus".action.set-column-width = "-10%";
                    "Mod+Shift+Equal".action.set-window-height = "+10%";
                    "Mod+Shift+Minus".action.set-window-height = "-10%";
                    "Mod+BracketLeft".action.consume-or-expel-window-left = [ ];
                    "Mod+BracketRight".action.consume-or-expel-window-right = [ ];
                    "Mod+Comma".action.consume-window-into-column = [ ];
                    "Mod+Period".action.expel-window-from-column = [ ];

                    # ─── Group: Focus movement (vim keys, crosses monitors) ──
                    "Mod+H".action.focus-column-or-monitor-left = [ ];
                    "Mod+L".action.focus-column-or-monitor-right = [ ];
                    "Mod+K".action.focus-window-or-monitor-up = [ ];
                    "Mod+J".action.focus-window-or-monitor-down = [ ];

                    # ─── Group: Focus movement (arrow keys, crosses monitors) ─
                    "Mod+Left".action.focus-column-or-monitor-left = [ ];
                    "Mod+Right".action.focus-column-or-monitor-right = [ ];
                    "Mod+Up".action.focus-window-or-monitor-up = [ ];
                    "Mod+Down".action.focus-window-or-monitor-down = [ ];

                    # ─── Group: Move windows (vim keys, crosses monitors) ─────
                    "Mod+Ctrl+H".action.move-column-left-or-to-monitor-left = [ ];
                    "Mod+Ctrl+L".action.move-column-right-or-to-monitor-right = [ ];
                    "Mod+Ctrl+K".action.move-window-up-or-to-workspace-up = [ ];
                    "Mod+Ctrl+J".action.move-window-down-or-to-workspace-down = [ ];

                    # ─── Group: Move windows (arrow keys, crosses monitors) ───
                    "Mod+Ctrl+Left".action.move-column-left-or-to-monitor-left = [ ];
                    "Mod+Ctrl+Right".action.move-column-right-or-to-monitor-right = [ ];
                    "Mod+Ctrl+Up".action.move-window-up-or-to-workspace-up = [ ];
                    "Mod+Ctrl+Down".action.move-window-down-or-to-workspace-down = [ ];

                    # ─── Group: Home/End column navigation ───────────────────
                    "Mod+Home".action.focus-column-first = [ ];
                    "Mod+End".action.focus-column-last = [ ];
                    "Mod+Ctrl+Home".action.move-column-to-first = [ ];
                    "Mod+Ctrl+End".action.move-column-to-last = [ ];

                    # ─── Group: Monitor cross-navigation ─────────────────────
                    # Critical for the desktop host's 3-monitor layout.
                    # Hierarchy: Shift=monitor axis, Ctrl=carry column,
                    # Ctrl+Alt=carry whole workspace.
                    "Mod+Shift+H".action.focus-monitor-left = [ ];
                    "Mod+Shift+J".action.focus-monitor-down = [ ];
                    "Mod+Shift+K".action.focus-monitor-up = [ ];
                    "Mod+Shift+L".action.focus-monitor-right = [ ];
                    "Mod+Shift+Ctrl+H".action.move-column-to-monitor-left = [ ];
                    "Mod+Shift+Ctrl+J".action.move-column-to-monitor-down = [ ];
                    "Mod+Shift+Ctrl+K".action.move-column-to-monitor-up = [ ];
                    "Mod+Shift+Ctrl+L".action.move-column-to-monitor-right = [ ];
                    "Mod+Shift+Ctrl+Alt+H".action.move-workspace-to-monitor-left = [ ];
                    "Mod+Shift+Ctrl+Alt+J".action.move-workspace-to-monitor-down = [ ];
                    "Mod+Shift+Ctrl+Alt+K".action.move-workspace-to-monitor-up = [ ];
                    "Mod+Shift+Ctrl+Alt+L".action.move-workspace-to-monitor-right = [ ];

                    # ─── Group: Workspaces 1–10 ──────────────────────────────
                    "Mod+1".action.focus-workspace = 1;
                    "Mod+2".action.focus-workspace = 2;
                    "Mod+3".action.focus-workspace = 3;
                    "Mod+4".action.focus-workspace = 4;
                    "Mod+5".action.focus-workspace = 5;
                    "Mod+6".action.focus-workspace = 6;
                    "Mod+7".action.focus-workspace = 7;
                    "Mod+8".action.focus-workspace = 8;
                    "Mod+9".action.focus-workspace = 9;
                    "Mod+0".action.focus-workspace = 10;
                    "Mod+Shift+1".action.move-window-to-workspace = 1;
                    "Mod+Shift+2".action.move-window-to-workspace = 2;
                    "Mod+Shift+3".action.move-window-to-workspace = 3;
                    "Mod+Shift+4".action.move-window-to-workspace = 4;
                    "Mod+Shift+5".action.move-window-to-workspace = 5;
                    "Mod+Shift+6".action.move-window-to-workspace = 6;
                    "Mod+Shift+7".action.move-window-to-workspace = 7;
                    "Mod+Shift+8".action.move-window-to-workspace = 8;
                    "Mod+Shift+9".action.move-window-to-workspace = 9;
                    "Mod+Shift+0".action.move-column-to-workspace = 10;

                    # ─── Group: Workspace stack scrolling ────────────────────
                    # J/K chord convention: Alt axis = workspace. Matches the
                    # existing hierarchy where Ctrl=carry and Shift=monitor.
                    # Upstream niri uses U/I but those are positionally
                    # meaningless on Engram.
                    "Mod+Alt+J".action.focus-workspace-down = [ ];
                    "Mod+Alt+K".action.focus-workspace-up = [ ];
                    "Mod+Ctrl+Alt+J".action.move-column-to-workspace-down = [ ];
                    "Mod+Ctrl+Alt+K".action.move-column-to-workspace-up = [ ];
                    "Mod+Page_Down".action.focus-workspace-down = [ ];
                    "Mod+Page_Up".action.focus-workspace-up = [ ];
                    "Mod+Ctrl+Page_Down".action.move-column-to-workspace-down = [ ];
                    "Mod+Ctrl+Page_Up".action.move-column-to-workspace-up = [ ];
                    "Mod+Shift+Page_Down".action.move-workspace-down = [ ];
                    "Mod+Shift+Page_Up".action.move-workspace-up = [ ];
                    "Mod+Tab".action.focus-workspace-previous = [ ]; # Hyprland parity

                    # ─── Group: Mouse wheel (workspace + column scroll) ──────
                    "Mod+WheelScrollDown" = {
                      cooldown-ms = 150;
                      action.focus-workspace-down = [ ];
                    };
                    "Mod+WheelScrollUp" = {
                      cooldown-ms = 150;
                      action.focus-workspace-up = [ ];
                    };
                    "Mod+Ctrl+WheelScrollDown" = {
                      cooldown-ms = 150;
                      action.move-column-to-workspace-down = [ ];
                    };
                    "Mod+Ctrl+WheelScrollUp" = {
                      cooldown-ms = 150;
                      action.move-column-to-workspace-up = [ ];
                    };
                    "Mod+WheelScrollRight".action.focus-column-right = [ ];
                    "Mod+WheelScrollLeft".action.focus-column-left = [ ];
                    "Mod+Ctrl+WheelScrollRight".action.move-column-right = [ ];
                    "Mod+Ctrl+WheelScrollLeft".action.move-column-left = [ ];

                    # ─── Group: Screenshots ──────────────────────────────────
                    "Print".action.screenshot = [ ];
                    "Ctrl+Print".action.screenshot-screen = [ ];
                    "Alt+Print".action.screenshot-window = [ ];
                    # Hyprland-parity: swappy clipboard annotator.
                    "Mod+Print".action.spawn-sh = "wl-paste | swappy -f -";

                    # ─── Group: Hardware media keys ──────────────────────────
                    "XF86AudioRaiseVolume" = {
                      allow-when-locked = true;
                      action.spawn = volumeUp;
                    };
                    "XF86AudioLowerVolume" = {
                      allow-when-locked = true;
                      action.spawn = volumeDown;
                    };
                    "XF86AudioMute" = {
                      allow-when-locked = true;
                      action.spawn = volumeMute;
                    };
                    "XF86AudioMicMute" = {
                      allow-when-locked = true;
                      action.spawn = micMute;
                    };
                    "XF86AudioPlay".action.spawn = playPause;
                    "XF86AudioNext".action.spawn = playerNext;
                    "XF86AudioPrev".action.spawn = playerPrev;
                    "XF86MonBrightnessUp" = {
                      allow-when-locked = true;
                      action.spawn = brightnessUp;
                    };
                    "XF86MonBrightnessDown" = {
                      allow-when-locked = true;
                      action.spawn = brightnessDown;
                    };

                    # ─── Group: Media (keyboard) ─────────────────────────────
                    # Mod+Space: play-pause; not a niri upstream default but
                    # doesn't collide with anything else we care about.
                    "Mod+Space".action.spawn = playPause;
                    "Mod+Shift+BracketLeft".action.spawn = playerPrev;
                    "Mod+Shift+BracketRight".action.spawn = playerNext;

                    # ─── Group: Volume keyboard aliases (desktop F-row) ──────
                    # Desktop keyboard has no hardware volume keys; F1/F2/F3
                    # mimic the universal laptop multimedia F-row layout
                    # (global default sink). Mod+Shift+F1/F2/F3 adjust only
                    # PipeWire nodes for the focused window's PID.
                    "Mod+F1".action.spawn = volumeMute;
                    "Mod+F2".action.spawn = volumeDown;
                    "Mod+F3".action.spawn = volumeUp;
                    "Mod+Shift+F1".action.spawn = [
                      (lib.getExe focusedAppAudio)
                      "mute"
                    ];
                    "Mod+Shift+F2".action.spawn = [
                      (lib.getExe focusedAppAudio)
                      "down"
                    ];
                    "Mod+Shift+F3".action.spawn = [
                      (lib.getExe focusedAppAudio)
                      "up"
                    ];

                    # ─── Group: Discoverability & system control ─────────────
                    "Mod+Shift+Slash".action.show-hotkey-overlay = [ ];
                    "Mod+Shift+E".action.quit = [ ];
                    "Ctrl+Alt+Delete".action.quit = [ ];
                    "Mod+Shift+P".action.power-off-monitors = [ ];
                    "Mod+Escape" = {
                      allow-inhibiting = false;
                      action.toggle-keyboard-shortcuts-inhibit = [ ];
                    };

                    # ─── Group: Notifications (swaync) ───────────────────────
                    "Mod+N".action.spawn = [
                      "swaync-client"
                      "-t"
                      "-sw"
                    ];
                    "Mod+Shift+N".action.spawn = [
                      "swaync-client"
                      "-C"
                      "-sw"
                    ];
                  };
                };

                # Fuzzel entry for reading-mode.sh so "reading" is findable
                # from the launcher.
                xdg.desktopEntries.reading-mode = {
                  name = "Reading";
                  genericName = "Reading Workspace";
                  comment = "Launch Readwise Reader, Emacs, and Pi on the reading workspace";
                  icon = "accessories-dictionary";
                  exec = "bash ${scriptsDir}/reading-mode.sh";
                  categories = [ "Utility" ];
                  terminal = false;
                };

                systemd.user.services.waybar-niri = {
                  Unit = {
                    Description = "Waybar (niri profile)";
                    Documentation = "https://github.com/Alexays/Waybar/wiki";
                    PartOf = [ "graphical-session.target" ];
                    After = [ "graphical-session.target" ];
                    ConditionEnvironment = "XDG_CURRENT_DESKTOP=niri";
                  };
                  Service = {
                    ExecStart = "${pkgs.waybar}/bin/waybar -c ${niriBarFile}";
                    ExecReload = "${pkgs.coreutils}/bin/kill -SIGUSR2 $MAINPID";
                    Restart = "on-failure";
                    RestartSec = 3;
                    KillMode = "mixed";
                  };
                  Install.WantedBy = [ "graphical-session.target" ];
                };
              }
            ))
          ]
        );
      };
  };
}
