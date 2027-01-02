# Dendritic Gaming Module
# Unified gaming configuration spanning system-level services (Steam, gamemode,
# gamescope) and user-level tools (MangoHUD, Vesktop, Heroic, Wine, etc.).
_:

{
  # ── NixOS class ──────────────────────────────────────────────────────
  flake.aspects.gaming.nixos =
    {
      pkgs,
      lib,
      config,
      ...
    }:
    let
      cfg = config.gaming;
    in
    {
      options.gaming = {
        enable = lib.mkEnableOption "gaming system services and packages";

        desktop = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Desktop Steam extras: gamemode, the NixOS gamescope module, the
            8BitDo udev rules and the SteamTinkerLaunch tooling.

            Turn this off on Jovian (SteamOS-style) hosts. Jovian already
            provides Steam, gamescope with cap_sys_nice, and an unfiltered
            `KERNEL=="hidraw*", TAG+="uaccess"` rule that covers every
            controller, so the 8BitDo rules add nothing. Its performance path is
            gamescope plus dmemcg-booster rather than gamemode, and nothing in
            Jovian invokes gamemoderun, so gamemode would sit inert.
          '';
        };
      };

      config = lib.mkIf cfg.enable {
        programs = {
          steam = {
            enable = true;
            extraCompatPackages = with pkgs; [ proton-ge-bin ];
            # Jovian hosts: wrap Jovian's Steam (no longer overlaid onto pkgs.steam)
            # and win over Jovian's own programs.steam.package definition.
            package = lib.mkForce (
              (pkgs.jovianPackages.steam or pkgs.steam).override {
                extraArgs = "-pipewire";
                extraLibraries =
                  pkgs: with pkgs; [
                    xorg.libXcursor
                    xorg.libXi
                    xorg.libXinerama
                    xorg.libXScrnSaver
                    libpng
                    libpulseaudio
                    libvorbis
                    stdenv.cc.cc.lib
                    libkrb5
                    keyutils
                  ];
              }
            );
          };
          gamemode = lib.mkIf cfg.desktop {
            enable = true;
            enableRenice = true;
          };
          gamescope = lib.mkIf cfg.desktop {
            enable = true;
            capSysNice = false;
          };
        };

        services.udev.extraRules = lib.mkIf cfg.desktop ''
          # 8BitDo Ultimate 2 Wireless - 2.4GHz/Dongle (DInput: gyro + back buttons)
          KERNEL=="hidraw*", ATTRS{idProduct}=="6012", ATTRS{idVendor}=="2dc8", MODE="0660", TAG+="uaccess"
          # 8BitDo Ultimate 2 Wireless - Bluetooth
          KERNEL=="hidraw*", KERNELS=="*2DC8:6012*", MODE="0660", TAG+="uaccess"
        '';

        environment.systemPackages = lib.mkIf cfg.desktop (
          with pkgs;
          [
            steamtinkerlaunch
            yad
            gamescope-wsi
          ]
        );
      };
    };

  # ── Home Manager class ─────────────────────────────────────────────
  flake.aspects.gaming.homeManager =
    {
      pkgs,
      lib,
      config,
      inputs,
      ...
    }:
    let
      cfg = config.gaming;

      # Shared Syncthing device IDs. A host must not declare itself as a peer, so
      # its own entry is filtered out via cfg.syncthing.device. See
      # lib/syncthing-hosts.nix for why this is a file rather than computed.
      syncthingHosts = import ../../lib/syncthing-hosts.nix;
      syncthingPeers = lib.removeAttrs syncthingHosts [ cfg.syncthing.device ];

      sources = import ../../_sources/generated.nix {
        inherit (pkgs)
          fetchurl
          fetchFromGitHub
          fetchgit
          dockerTools
          ;
      };

      # Manual GE-Proton 8-25 pin: avoids Wine 9+ legacy OpenGL regression (blank TLOPO world).
      geProton825 = pkgs.stdenvNoCC.mkDerivation {
        pname = "GE-Proton";
        version = "8-25";
        src = pkgs.fetchurl {
          url = "https://github.com/GloriousEggroll/proton-ge-custom/releases/download/GE-Proton8-25/GE-Proton8-25.tar.gz";
          hash = "sha512-KHsQutIR5HF3IBfagBCJ2uKoOh2lClhLdePBwlM5do5anyXEzQz32weqbFiHq+Pokoyug1pbIcWMleX9DdP2Xg==";
        };
        dontConfigure = true;
        dontBuild = true;
        dontFixup = true;
        installPhase = ''
          runHook preInstall
          mkdir -p "$out"
          cp -a ./. "$out/"
          runHook postInstall
        '';
      };

      # Shared UMU Proton launcher: pin installer via nvfetcher, writable prefix,
      # first-install flock + silent NSIS /S, optional one-shot winetricks.
      mkUmuLauncher =
        {
          id,
          command ? id,
          desktopName,
          prefix,
          source,
          launcherPath,
          winetricks ? [ ],
          # OctoLauncher only; omit elsewhere to keep .desktop identical.
          startupWMClass ? null,
          protonPath ? null,
        }:
        let
          launcher = "${prefix}/${launcherPath}";
          winetricksMarker = "${prefix}/.${id}-winetricks-v1";
          wrapper = pkgs.writeShellApplication {
            name = command;
            runtimeInputs = [
              pkgs.umu-launcher
              pkgs.util-linux
            ]
            ++ lib.optionals (winetricks != [ ]) [ pkgs.winetricks ];
            text = ''
              export WINEPREFIX=${lib.escapeShellArg prefix}
              export GAMEID=umu-${id}
              export PROTON_VERB=waitforexitandrun
              ${lib.optionalString (protonPath != null) ''
                export PROTONPATH=${lib.escapeShellArg "${protonPath}"}
              ''}
              launcher=${lib.escapeShellArg launcher}
              ${lib.optionalString (winetricks != [ ]) ''
                marker=${lib.escapeShellArg winetricksMarker}
              ''}
              if [[ ! -f $launcher ]]; then
                exec 9>"$XDG_RUNTIME_DIR/${command}-install.lock"
                flock 9
                if [[ ! -f $launcher ]]; then
                  /run/wrappers/bin/mullvad-exclude umu-run ${source.src} /S
                fi
                flock -u 9
                exec 9>&-
                if [[ ! -f $launcher ]]; then
                  echo "${command}: install failed; missing $launcher" >&2
                  exit 1
                fi
              fi
              ${lib.optionalString (winetricks != [ ]) ''
                if [[ ! -f $marker ]]; then
                  exec 9>"$XDG_RUNTIME_DIR/${command}-winetricks.lock"
                  flock 9
                  if [[ ! -f $marker ]]; then
                    /run/wrappers/bin/mullvad-exclude umu-run winetricks ${lib.escapeShellArgs winetricks}
                    touch "$marker"
                  fi
                  flock -u 9
                  exec 9>&-
                fi
              ''}
              cd "''${launcher%/*}"
              exec /run/wrappers/bin/mullvad-exclude umu-run "$launcher" "$@"
            '';
          };
          desktop = pkgs.makeDesktopItem (
            {
              name = command;
              inherit desktopName;
              exec = "${wrapper}/bin/${command} %U";
              categories = [ "Game" ];
            }
            // lib.optionalAttrs (startupWMClass != null) {
              extraConfig.StartupWMClass = startupWMClass;
            }
          );
        in
        pkgs.symlinkJoin {
          name = "${command}-${source.version}";
          paths = [
            wrapper
            desktop
          ];
        };

      # Official Windows OctoLauncher under UMU-Proton. Nix pins the bootstrap installer;
      # the prefix (launcher/client/addons/settings) stays writable for the self-updater.
      # Version/hash managed by nvfetcher (nvfetcher.toml [octowow]).
      octowow = mkUmuLauncher {
        id = "octowow";
        command = "octo-launcher";
        desktopName = "OctoLauncher";
        prefix = cfg.octowow.prefixPath;
        source = sources.octowow;
        launcherPath = "drive_c/users/steamuser/AppData/Local/Programs/OctoLauncher/OctoLauncher.exe";
        startupWMClass = "OctoLauncher";
      };

      # Official SWG Restoration installer under UMU-Proton. Nix pins the bootstrap
      # installer; the prefix stays writable for the self-updater.
      # Version/hash managed by nvfetcher (nvfetcher.toml [swgr]).
      swgr = mkUmuLauncher {
        id = "swgr";
        command = "swg-restoration";
        desktopName = "SWG Restoration";
        prefix = cfg.swgr.prefixPath;
        source = sources.swgr;
        launcherPath = "drive_c/SWG Restoration/SWG Restoration.exe";
        winetricks = [
          "win10"
          "hidewineexports=enable"
          "windowmanagerdecorated=n"
          "windowmanagermanaged=y"
          "d3dcompiler_43"
          "d3dx10"
          "d3dx9"
          "d3dx9_39"
          "dxvk"
          "xact"
          "xact_x64"
          "vcrun2022"
        ];
      };

      # Official TLOPO Windows installer under UMU-Proton. Nix pins the bootstrap
      # installer; the prefix stays writable for the launcher self-updater.
      # Version/hash managed by nvfetcher (nvfetcher.toml [tlopo]).
      tlopo = mkUmuLauncher {
        id = "tlopo";
        desktopName = "The Legend of Pirates Online";
        prefix = cfg.tlopo.prefixPath;
        source = sources.tlopo;
        launcherPath = "drive_c/Program Files/TLOPO/launcher.exe";
        protonPath = geProton825;
      };

      # Wrapper that excludes cloud-save games, rescues DRM-free/non-Steam games
      ludusaviBackupWrapper =
        pkgs.writers.writePython3Bin "ludusavi-backup-wrapper"
          {
            libraries = with pkgs.python3Packages; [ pyyaml ];
            flakeIgnore = [ "E501" ];
          }
          ''
            import os
            import sys
            import re
            import glob

            CONFIG_PATH = os.path.expanduser("~/.config/ludusavi/config.yaml")
            MANIFEST_PATH = os.path.expanduser("~/.config/ludusavi/manifest.yaml")
            STEAM_LIBS = [
                os.path.expanduser("~/.local/share/Steam/steamapps"),
                "/mnt/nvme/SteamLibrary/steamapps",
            ]
            LUDUSAVI = "${pkgs.ludusavi}/bin/ludusavi"


            def load_config():
                import yaml
                with open(CONFIG_PATH) as f:
                    return yaml.safe_load(f)


            def save_config(config):
                import yaml
                with open(CONFIG_PATH, "w") as f:
                    yaml.dump(config, f, default_flow_style=False, sort_keys=False)


            def find_cloud_games(names):
                import yaml
                cloud_games = set()
                current = None
                in_cloud = False
                stores = {"epic", "gog", "origin", "steam", "uplay"}
                with open(MANIFEST_PATH) as manifest:
                    for line in manifest:
                        if line and not line[0].isspace():
                            header = line.rstrip()
                            if not header.endswith(":"):
                                current = None
                            else:
                                name = header[:-1]
                                if name.startswith('"'):
                                    name = yaml.safe_load(name)
                                current = name if name in names else None
                            in_cloud = False
                        elif current:
                            if line == "  cloud:\n":
                                in_cloud = True
                            elif in_cloud:
                                if not line.startswith("    "):
                                    in_cloud = False
                                else:
                                    store, _, value = line.strip().partition(":")
                                    if store in stores and value.strip() == "true":
                                        cloud_games.add(current)
                return cloud_games


            def build_compatdata_map(backup_path):
                import yaml
                name_to_cid = {}
                for d in glob.glob(f"{backup_path}/*/"):
                    mapping = os.path.join(d, "mapping.yaml")
                    if not os.path.exists(mapping):
                        continue
                    with open(mapping) as f:
                        data = yaml.safe_load(f)
                    game_name = data.get("name", "")
                    name_to_cid[game_name] = None
                    for fpath in data.get("backups", [{}])[0].get("files", {}):
                        m = re.search(r"compatdata/(\d+)", fpath)
                        if m:
                            name_to_cid[game_name] = m.group(1)
                            break
                return name_to_cid


            def has_appmanifest(cid):
                if not cid:
                    return False
                for lib in STEAM_LIBS:
                    if os.path.exists(f"{lib}/appmanifest_{cid}.acf"):
                        return True
                return False


            # Live-service games with server-side state — no local saves to back up
            force_exclude = {
                "Lethal Company", "MultiVersus", "Payday 3",
                "The Finals", "Webfishing", "Marvel Rivals",
                "Sea of Thieves",
            }

            # ── Main ──
            backup_path = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/Games/Saves/ammars-pc")
            name_to_cid = build_compatdata_map(backup_path)

            # Ignoring a game only prevents backup; ignoring its compatdata path
            # prevents Ludusavi from scanning it during backup discovery.
            config = load_config()
            ignored_paths = set(config["backup"]["filter"].get("ignoredPaths", []))
            for game in force_exclude:
                if cid := name_to_cid.get(game):
                    ignored_paths.update(f"{lib}/compatdata/{cid}" for lib in STEAM_LIBS)
            config["backup"]["filter"]["ignoredPaths"] = sorted(ignored_paths)
            save_config(config)

            # Ludusavi's cloud filter intentionally keeps games with existing
            # backups. Read their cloud metadata directly instead of running two
            # full previews across the entire manifest.
            cloud_games = find_cloud_games(name_to_cid.keys())

            rescued = set()
            for game in cloud_games:
                cid = name_to_cid.get(game)
                if cid and not has_appmanifest(cid):
                    rescued.add(game)

            ignored = sorted((cloud_games - rescued) | force_exclude)
            config = load_config()
            config["backup"]["ignoredGames"] = ignored
            config["backup"]["filter"]["cloud"] = {
                "exclude": True,
                "epic": True, "gog": True, "origin": True, "steam": True, "uplay": True,
            }
            save_config(config)

            os.execvp(LUDUSAVI, [
                LUDUSAVI, "--try-manifest-update", "backup",
                "--path", backup_path, "--force"
            ])
          '';

      syndicator =
        inputs.nix-warcraft.packages.${pkgs.stdenv.hostPlatform.system}.syndicator.overrideAttrs
          (old: {
            nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ pkgs.lua5_1 ];
            postFixup = (old.postFixup or "") + ''
              search="$out/Syndicator/Search/CheckItem.lua"
              requireAnchor() {
                if ! grep -Fq "$1" "$search"; then
                  echo "Syndicator keyword patch: missing anchor: $1" >&2
                  exit 1
                fi
              }
              requireAnchor 'local function AddKeywordDirect(keyword, check, group)'
              requireAnchor 'local sortedKeywords = {}'
              requireAnchor 'function addonTable.Search.RebuildKeywordList()'
              requireAnchor 'function addonTable.Search.ClearCache()'
              requireAnchor 'Syndicator.Search.ClearCache = addonTable.Search.ClearCache'
              if ! grep -Pzq '  for key in pairs\(KEYWORDS_TO_CHECK\) do\n    table\.insert\(sortedKeywords, key\)\n  end\n  table\.sort\(sortedKeywords\)' "$search"; then
                echo 'Syndicator keyword patch: missing keyword sort loop' >&2
                exit 1
              fi
              cat ${pkgs.writeText "syndicator-keywords.lua" ''

                -- local patch (nix): expose dynamic keywords and rebuild without duplicate search entries.
                local rebuildKeywordList = addonTable.Search.RebuildKeywordList
                function addonTable.Search.RebuildKeywordList()
                  sortedKeywords = {}
                  rebuildKeywordList()
                end

                function Syndicator.Search.AddKeyword(keyword, check, group)
                  AddKeywordDirect(keyword, check, group)
                  addonTable.Search.RebuildKeywordList()
                  Syndicator.Search.ClearCache()
                end
              ''} >> "$search"
              luac -p "$search"
            '';
          });

      # One GE-Proton for nix-warcraft, Lightforge and Lutris, bumped with nixpkgs.
      wowProton = pkgs.proton-ge-bin;

      # Lightforge launches WoW from nix-warcraft's prefix and Battle.net. Patches,
      # written against the locked rev (a lightforge bump that breaks them fails CI):
      # - nix-managed-addons: off the folders in .nix-wow-managed-addons
      # - adopted-prefix: accept the real install where it expects its symlink
      # It finds wowProton through STEAM_EXTRA_COMPAT_TOOLS_PATHS; the pin is in
      # home.activation.lightforgeSharedPrefix.
      lightforge =
        let
          lf = inputs.lightforge.packages.${pkgs.stdenv.hostPlatform.system};
          patched = lf.lightforge.override {
            lightforge-unwrapped = lf.lightforge-unwrapped.overrideAttrs (old: {
              patches = (old.patches or [ ]) ++ [
                ../../pkgs/lightforge/nix-managed-addons.patch
                ../../pkgs/lightforge/adopted-prefix.patch
              ];
            });
          };
          compatTools = pkgs.linkFarm "lightforge-compat-tools" [
            {
              name = wowProton.version;
              path = wowProton.steamcompattool;
            }
          ];
        in
        pkgs.symlinkJoin {
          inherit (patched) name meta;
          paths = [ patched ];
          nativeBuildInputs = [ pkgs.makeWrapper ];
          postBuild = ''
            for bin in $out/bin/*; do
              wrapProgram "$bin" --prefix STEAM_EXTRA_COMPAT_TOOLS_PATHS : ${compatTools}
            done
          '';
        };

      # The official TSM Desktop app (Electron AppImage). It cannot update itself from
      # the store; nvfetcher bumps it.
      tsmApp =
        let
          inherit (sources.tsm-app) version src;
          pname = "tradeskillmaster";
          contents = pkgs.appimageTools.extract { inherit pname version src; };
        in
        pkgs.appimageTools.wrapType2 {
          inherit pname version src;
          extraInstallCommands = ''
            install -Dm444 ${contents}/TradeSkillMaster.desktop $out/share/applications/tradeskillmaster.desktop
            substituteInPlace $out/share/applications/tradeskillmaster.desktop \
              --replace-fail 'Exec=AppRun' 'Exec=tradeskillmaster'
            install -Dm444 ${contents}/tradeskillmaster.png $out/share/pixmaps/tradeskillmaster.png
          '';
        };

      # Lightforge with TSM beside it. TSM opens with Lightforge (so prices sync before
      # login) and closes once Lightforge and WoW have both been gone for five minutes,
      # time for TSM to pick up what the game saved at logout. Reopening Lightforge in
      # that window keeps it open. A TSM already running is left alone.
      lightforgeWithTsm = pkgs.writeShellApplication {
        name = "lightforge-with-tsm";
        runtimeInputs = [
          pkgs.procps
          pkgs.coreutils
          pkgs.util-linux
        ];
        text = ''
          busy() { pgrep -x lightforge-gui >/dev/null || pgrep -fi 'wow\.exe' >/dev/null; }
          # comm is cut to 15 characters; Electron's main process is the oldest.
          started=""
          if ! pgrep -x tradeskillmaste >/dev/null; then
            # Own session: closing a terminal that ran this must not take TSM with it.
            setsid -f ${lib.getExe tsmApp} --no-sandbox >/dev/null 2>&1
            started=1
          fi
          status=0
          ${lib.getExe' lightforge "lightforge-gui"} "$@" || status=$?
          if [ -n "$started" ]; then
            # Detached and deaf to SIGHUP, so a terminal launch returns and may close.
            (
              trap "" HUP
              while :; do
                while busy; do sleep 15; done
                sleep 300
                busy || break
              done
              pkill -o -x tradeskillmaste || true
            ) >/dev/null 2>&1 &
          fi
          exit "$status"
        '';
      };

      # nix-warcraft's launchers read this to find a runtime outside ~/.local/share/Steam.
      wowRuntimeEnv = lib.optionalAttrs (cfg.wowForever.enable && cfg.wowForever.steamRuntime != null) {
        STEAM_RUNTIME_ENTRY_POINT = cfg.wowForever.steamRuntime;
      };

      # single_queue: vkd3d's async compute queues stall on this amdgpu ("Fence fallback timer expired on ring comp_1.x"), hitching the game.
      wowExec =
        cmd:
        "env VKD3D_CONFIG=single_queue ${lib.optionalString cfg.wowForever.mullvadExclude "/run/wrappers/bin/mullvad-exclude "}${lib.getExe wowSynced} ${cmd}";

      # Saves, pulls and pushes WTF/Account; see the script for why not nix-warcraft's.
      wowWtfSync = pkgs.writeShellApplication {
        name = "wow-wtf-sync";
        runtimeInputs = with pkgs; [
          coreutils
          findutils
          git
          libnotify
          openssh
          procps
          util-linux
        ];
        text = ''
          export WTF_DIR=${lib.escapeShellArg config.programs.wow.versions.forever.wtfDir}
          export WTF_BRANCH=main
          export WTF_LOCAL_FILES=${lib.escapeShellArg (lib.concatLines cfg.wowForever.localWtfFiles)}
          export GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=10"
        ''
        + builtins.readFile ../../pkgs/wow-wtf-sync/wow-wtf-sync.sh;
      };

      # Keeps the addons Lightforge installed the same on every host; see the script.
      wowAddonSync = pkgs.writeShellApplication {
        name = "wow-addon-sync";
        runtimeInputs = [
          lightforge
          pkgs.procps
          pkgs.python3
        ];
        text = ''
          export WTF_DIR=${lib.escapeShellArg config.programs.wow.versions.forever.wtfDir}
          exec python3 ${../../pkgs/wow-wtf-sync/addons.py} "$@"
        '';
      };

      # Sync before a launcher opens. Through systemd, so Steam's library paths do not
      # reach git and only one sync runs. A slow or failed sync never blocks the game, but
      # files being changed right now do. The background sleep keeps that lock until the
      # launcher is up and the sync can see it running.
      wowSynced = pkgs.writeShellScriptBin "wow-synced" ''
        (
          unset LD_LIBRARY_PATH LD_PRELOAD
          ${pkgs.coreutils}/bin/timeout 60 ${pkgs.systemd}/bin/systemctl --user start wow-wtf-pull.service
          git=${lib.escapeShellArg config.programs.wow.versions.forever.wtfDir}/.git
          if [ -d "$git" ]; then
            exec 8>"$git/wow-write.lock"
            ${pkgs.util-linux}/bin/flock -s 8
            ${lib.getExe wowAddonSync} settle 8>&-
            ${pkgs.coreutils}/bin/sleep 120 >/dev/null 2>&1 &
          fi
        ) || true
        exec "$@"
      '';

      # Sync once WoW has closed, and ask for gamemode while it runs.
      wowWtfWatcher = pkgs.writeShellApplication {
        name = "wow-wtf-watcher";
        runtimeInputs = with pkgs; [
          coreutils
          gamemode
          procps
          systemd
        ];
        text = ''
          while :; do
            until pid=$(pgrep -o -f '[Ww]ow\.exe'); do sleep 10; done
            gamemoded --request="$pid" || true
            while pgrep -f '[Ww]ow\.exe' >/dev/null; do sleep 10; done
            # Let WoW finish writing its settings.
            sleep 30
            systemctl --user start wow-wtf-pull.service || true
          done
        '';
      };
    in
    {
      imports = [ inputs.nix-warcraft.homeManagerModules.default ];

      options.gaming = {
        enable = lib.mkEnableOption "gaming user-level tools and launchers";

        desktop = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Desktop launcher extras: Hydra, Heroic, Lutris, BoilR, protonup-qt,
            Vesktop and the capture tools.

            Turn this off on Jovian (SteamOS-style) hosts, which play through
            Steam alone. Hydra belongs to this group deliberately: it is a
            desktop acquisition tool and is not wanted on a console.

            protontricks and winetricks are deliberately NOT in this group.
            They repair game prefixes rather than launch games, and a Jovian
            host has no package manager to fall back on for that.
          '';
        };

        syncthing = {
          enable = lib.mkEnableOption "Syncthing save sync";

          device = lib.mkOption {
            type = lib.types.str;
            description = ''
              This host's key in lib/syncthing-hosts.nix. Used to exclude the
              host from its own peer list, since Syncthing must not be handed
              itself as a peer.

              Required whenever `syncthing.enable` is true. It cannot be derived
              from the hostname: Home Manager exposes no `networking.hostName`,
              and the standalone configurations (where `nixosConfig` is null)
              cannot reach the NixOS hostname either.
            '';
          };
        };

        ludusavi = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = cfg.enable;
            description = "Ludusavi save backup (auto-enabled when gaming is on)";
          };
          backupPath = lib.mkOption {
            type = lib.types.str;
            default = "${config.home.homeDirectory}/Games/Saves";
            description = "Path for Ludusavi backups (set per-host for subdirectory separation)";
          };
          timerInterval = lib.mkOption {
            type = lib.types.str;
            default = "hourly";
            description = "Systemd timer OnCalendar interval";
          };
        };

        octowow = {
          enable = lib.mkEnableOption "OctoWoW official launcher via UMU-Proton";
          prefixPath = lib.mkOption {
            type = lib.types.str;
            default = "${config.xdg.dataHome}/octowow/prefix";
            description = "Writable Proton prefix for OctoLauncher";
          };
        };

        swgr = {
          enable = lib.mkEnableOption "SWG Restoration launcher via UMU-Proton";
          prefixPath = lib.mkOption {
            type = lib.types.str;
            default = "${config.xdg.dataHome}/swgr/prefix";
            description = "Writable Proton prefix for SWG Restoration";
          };
        };

        wowForever = {
          enable = lib.mkEnableOption "World of Warcraft Forever via Battle.net under Proton (nix-warcraft)";
          prefixPath = lib.mkOption {
            type = lib.types.str;
            default = "${config.xdg.dataHome}/wineprefixes/battlenet-wow";
            description = "Writable Proton compat-data directory for Battle.net and WoW";
          };
          steamRuntime = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "SteamLinuxRuntime_4 _v2-entry-point, when it is not in the default Steam library";
          };
          mullvadExclude = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Start the launchers through mullvad-exclude. Turn off on hosts without Mullvad, which lack that wrapper";
          };
          excludeAddons = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ "wow-console-port" ];
            description = "nvfetcher addon sources to leave off this host";
          };
          localWtfFiles = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "Git globs under WTF that stay on this host: never uploaded, never replaced by the sync";
          };
        };

        tlopo = {
          enable = lib.mkEnableOption "The Legend of Pirates Online launcher via UMU-Proton";
          prefixPath = lib.mkOption {
            type = lib.types.str;
            default = "${config.xdg.dataHome}/tlopo/prefix";
            description = "Writable Proton prefix for TLOPO";
          };
        };
      };

      config = lib.mkIf cfg.enable {
        home = {
          # Point Lightforge at nix-warcraft's prefix (one prefix, one Battle.net)
          # and pin it to wowProton. Lightforge writes its own config, so these
          # top-level keys are set in place, only when the file already exists.
          activation.lightforgeSharedPrefix = lib.mkIf cfg.wowForever.enable (
            lib.hm.dag.entryAfter [ "writeBoundary" ] ''
              $DRY_RUN_CMD ${lib.getExe pkgs.python3} ${../../pkgs/lightforge/set-config.py} \
                "${config.xdg.configHome}/lightforge/config.toml" \
                prefix_dir=${cfg.wowForever.prefixPath} \
                default_proton=${wowProton.version} \
                battle_net_proton=${wowProton.version}
            ''
          );

          # nix-warcraft's layout switcher only declares Retail; Forever skips it as out of date.
          activation.wowLayoutForever = lib.mkIf cfg.wowForever.enable (
            lib.hm.dag.entryAfter [ "wowAddons" ] ''
              $DRY_RUN_CMD sed -i 's/^## Interface: .*/## Interface: 120100, 16001/' \
                "${config.programs.wow.versions.forever.addonDir}/HMUILayout/HMUILayout.toc"
            ''
          );

          sessionVariables = {
            DXVK_HDR = "1";
            WINE_LARGE_ADDRESS_AWARE = "1";
          }
          // wowRuntimeEnv;

          # Skip Mullvad like the other game launchers, with the same vkd3d fix as the
          # desktop entries below. Aliases, not wrappers: the upstream launchers live
          # inside their packages and can't be shadowed by name.
          shellAliases = lib.mkIf cfg.wowForever.enable (
            lib.genAttrs [
              "wow-battlenet"
              "wow-battlenet-install"
              "wow-forever"
            ] wowExec
            // {
              lightforge-gui = wowExec "lightforge-with-tsm";
            }
          );

          packages =
            with pkgs;
            # Proton maintenance tools. These repair game prefixes — missing
            # redistributables, DLL overrides — and Jovian supplies no equivalent,
            # so they are not "desktop launcher extras". Grouping them behind
            # cfg.desktop removed them from the Steam Machine and the Steam Deck,
            # which is exactly where a Jovian host needs them: there is no distro
            # package manager to fall back on for fixing a prefix.
            [
              protontricks
              winetricks
            ]
            ++ lib.optionals cfg.ludusavi.enable [
              ludusavi
            ]
            ++ lib.optionals cfg.desktop [
              gpu-screen-recorder
              gpu-screen-recorder-gtk
              wine-wayland
              heroic
              hydralauncher
              umu-launcher
              boilr
              protonup-qt
            ]
            ++ lib.optionals cfg.wowForever.enable [
              lightforge
              lightforgeWithTsm
              wowWtfSync
              wowAddonSync
              tsmApp
            ]
            ++ lib.optionals cfg.octowow.enable [
              octowow
            ]
            ++ lib.optionals cfg.swgr.enable [
              swgr
            ]
            ++ lib.optionals cfg.tlopo.enable [
              tlopo
            ];
        };

        xdg.desktopEntries = lib.mkIf cfg.wowForever.enable {
          bnet.exec = lib.mkForce (wowExec "wow-battlenet --disable-gpu");
          wow-forever.exec = lib.mkForce (wowExec "wow-forever");
          # Same id as the package's entry, so this one shadows it. The game inherits
          # Lightforge's environment, Mullvad exclusion included.
          "pro.tuxcore.Lightforge" = {
            name = "Lightforge";
            genericName = "Battle.net Games Launcher";
            exec = wowExec "lightforge-with-tsm";
            icon = "pro.tuxcore.Lightforge";
            categories = [ "Game" ];
            settings.StartupWMClass = "pro.tuxcore.Lightforge";
          };
        };

        # Syncthing for game save sync (Desktop ↔ Deck ↔ theoden)
        services.syncthing = lib.mkIf cfg.syncthing.enable {
          enable = true;

          # Device IDs are cert-derived and therefore per-install: a reinstalled
          # host gets a new one. Keep the declared peers enforced, but do not
          # delete a device added by hand after a reinstall. With the default
          # (true), Home Manager removes every undeclared peer on each
          # activation — which is why the previous "pair via web UI" comment
          # here never actually survived a switch.
          overrideDevices = false;

          settings = {
            devices = syncthingPeers;
            folders."game-saves" = {
              path = "${config.home.homeDirectory}/Games/Saves";
              id = "game-saves";
              # Every peer: all hosts hold the same sendreceive folder.
              devices = lib.attrNames syncthingPeers;
            };
          };
        };

        systemd.user = lib.mkMerge [
          # Shells read home.sessionVariables; app-menu launches only see environment.d.
          { sessionVariables = wowRuntimeEnv; }
          # Git writes WTF/.git objects read-only; Battle.net scans the game folder after each
          # sync, fails to clear the read-only flag, and keeps asking to update.
          (lib.mkIf cfg.wowForever.enable (
            let
              gitDir = "${cfg.wowForever.prefixPath}/pfx/drive_c/Program Files (x86)/World of Warcraft/_forever_/WTF/.git";
            in
            {
              services = {
                # Each host's WTF is a hand-made clone of github.com/ananjiani/wow-wtf.
                wow-wtf-pull = {
                  Unit.Description = "Sync WoW settings and addons between hosts";
                  Service = {
                    Type = "oneshot";
                    ExecStartPre = "-${lib.getExe wowAddonSync} record";
                    ExecStart = lib.getExe wowWtfSync;
                    ExecStartPost = "-${lib.getExe wowAddonSync} apply";
                    # Long enough for a new host to install every addon.
                    TimeoutStartSec = "30min";
                  };
                  Install.WantedBy = [ "default.target" ];
                };
                wow-wtf-watcher = {
                  Unit.Description = "Sync WoW settings after the game closes";
                  Service = {
                    ExecStart = lib.getExe wowWtfWatcher;
                    Restart = "on-failure";
                    RestartSec = 30;
                  };
                  Install.WantedBy = [ "default.target" ];
                };
                wow-wtf-writable = {
                  Unit.Description = "Keep the WoW WTF git repo writable for Battle.net";
                  Service = {
                    Type = "oneshot";
                    ExecStart = "${pkgs.writeShellScript "wow-wtf-writable" ''
                      [ -d "${gitDir}" ] && ${pkgs.coreutils}/bin/chmod -R u+w "${gitDir}"
                      exit 0
                    ''}";
                  };
                  Install.WantedBy = [ "default.target" ];
                };
              };
              paths.wow-wtf-writable = {
                Unit.Description = "Watch the WoW WTF git repo for new read-only objects";
                Path = {
                  PathChanged = [
                    "${gitDir}/refs/heads/main"
                    "${gitDir}/objects/pack"
                  ];
                  Unit = "wow-wtf-writable.service";
                };
                Install.WantedBy = [ "default.target" ];
              };
            }
          ))
          # Ludusavi systemd user timer for automated save backups
          (lib.mkIf cfg.ludusavi.enable {
            services.ludusavi-backup = {
              Unit = {
                Description = "Ludusavi save backup";
                Documentation = "https://github.com/mtkennerly/ludusavi";
                After = [ "network-online.target" ];
                Wants = [ "network-online.target" ];
              };
              Service = {
                Type = "oneshot";
                ExecStart = "${ludusaviBackupWrapper}/bin/ludusavi-backup-wrapper ${cfg.ludusavi.backupPath}";
              };
            };
            timers.ludusavi-backup = {
              Unit = {
                Description = "Ludusavi save backup timer";
              };
              Install = {
                WantedBy = [ "timers.target" ];
              };
              Timer = {
                OnCalendar = cfg.ludusavi.timerInterval;
                Persistent = true;
              };
            };
          })
        ];

        programs = {
          wow = lib.mkIf cfg.wowForever.enable {
            enable = true;
            # Defaults read osConfig and nix-warcraft's own inputs, which standalone HM lacks.
            protonPackage = wowProton.steamcompattool;
            uiLayoutName = lib.mkDefault "16:9";
            prefixDir = cfg.wowForever.prefixPath;
            # Upstream hardcodes these to the default prefix instead of following prefixDir.
            versions.forever = {
              addonDir = "${cfg.wowForever.prefixPath}/pfx/drive_c/Program Files (x86)/World of Warcraft/_forever_/Interface/AddOns";
              wtfDir = "${cfg.wowForever.prefixPath}/pfx/drive_c/Program Files (x86)/World of Warcraft/_forever_/WTF";
              # Keep hand installs; Nix only resets the managed folders below.
              mutableAddOns = true;
              # Upstream builds that ship a Forever (16001) TOC. Questie comes from its upstream
              # bundle (nvfetcher wow-questie) so QuestieDB always matches its contract.
              addonPackages =
                (with inputs.nix-warcraft.packages.${pkgs.stdenv.hostPlatform.system}; [
                  angleur
                  auctionator
                  baganator
                  bug-grabber
                  bugsack
                  forever-loot-sparkles
                  opie
                  spoken
                  whats-training
                ])
                ++ [ syndicator ]
                ++ (import ../../pkgs/wow-addons {
                  inherit pkgs;
                  sources = lib.removeAttrs sources cfg.wowForever.excludeAddons;
                })
                ++ [ (pkgs.runCommand "wow-local-addons" { } "cp -r ${./wow-addons} $out") ];
            };
          };

          # Lutris with nix-managed GE-Proton runner (no Lutris runner downloads).
          lutris = lib.mkIf cfg.desktop {
            enable = true;
            protonPackages = [ pkgs.proton-ge-bin ];
          };

          mangohud = {
            enable = true;
            settings = {
              cpu_stats = true;
              cpu_temp = true;
              # core_load = true;
              gpu_stats = true;
              gpu_temp = true;
              fps = true;
              frametime = true;
              frame_timing = true;
              hdr = true;
            };
          };
          vesktop = lib.mkIf cfg.desktop {
            enable = true;
            settings = {
              discordBranch = "stable";
              transparencyOption = "none";
              tray = true;
              autoStartMinimized = true;
              hardwareAcceleration = true;
              minimizeToTray = true;
            };
            vencord.settings = {
              useQuickCss = true;
              plugins = {
                ClearURLs.enable = true;
                SilentTyping.enable = true;
                VoiceChatDoubleClick.enable = true;
                WebKeybinds.enable = true;
                QuickReply.enable = true;
                NoTypingAnimation.enable = true;
                MessageLogger.enable = true;
                BetterFolders.enable = true;
              };
            };
          };
        };
      };
    };
}
