# Steam Machine — Jovian NixOS configuration
#
# Replaces stock SteamOS on the internal NVMe. See
# .agents/plans/2026-09-29-steam-machine-jovian-nixos.md.
#
# Managed Home Manager: one nixos-anywhere run deploys everything.
{
  config,
  pkgs,
  lib,
  inputs,
  pkgs-stable,
  ...
}:

{
  imports = [
    ./hardware-configuration.nix
    ./disk-config.nix
    inputs.jovian-fremont.nixosModules.default
    inputs.home-manager-unstable.nixosModules.home-manager
    ../_profiles/base.nix
    ../_profiles/secrets.nix
    ../../modules/nixos/bluetooth.nix
    ../../modules/nixos/tailscale.nix
    ../../modules/nixos/networking.nix
  ];

  # ── Jovian Steam Machine ───────────────────────────────────────────
  # Do not declare the Jovian overlay here. Importing the Jovian module
  # already applies it: modules/default.nix -> modules/jovian/default.nix
  # -> modules/jovian/overlay.nix sets `nixpkgs.overlays`. Assigning it
  # again runs the overlay twice, and the second pass re-appends patches
  # (e.g. pkgs/mangohud), which breaks the build.
  jovian = {
    devices.steammachine = {
      enable = true;
      # Metadata and the F7F0108.cab payload are hash-pinned by Nix via
      # pkgs.fremont-hw-support, so a network remote cannot be tampered with
      # in transit. Flashing stays manual: autoUpdate is left at its default
      # of false, and a BIOS update cannot be rolled back by a NixOS generation.
      enableFwupdBiosUpdates = true;
    };
    steam = {
      enable = true;
      autoStart = true;
      user = "ammar";
      desktopSession = "plasma";
      # Jovian launcher bypasses NixOS Steam wrapper; reuse declared extra tools.
      environment = {
        STEAM_EXTRA_COMPAT_TOOLS_PATHS =
          lib.makeSearchPathOutput "steamcompattool" ""
            config.programs.steam.extraCompatPackages;
      };
    };
    decky-loader = {
      enable = true;
      # Run plugins as 'ammar' so $HOME matches the Steam library and
      # RetroDECK paths.
      user = "ammar";
      # Decky 3.x cannot load into Steam clients from December 2026 on. Upstream
      # Jovian already ships 4.0.0; drop this once jovian-fremont does too.
      package = pkgs.callPackage (import "${inputs.jovian-fremont}/pkgs/decky-loader/generic.nix" {
        version = "4.0.0";
        srcHash = "sha256-zsEwAj44ZZSJRuge2xCBYXE5By24YdNJBl2KBSU4UTA=";
        depsHash = "sha256-MhO7iyLW//51vaGjMIJdqWJRn8FRp3g8ofFQYAsradk=";
      }) { };
      # Decky runs these to clear a stale CEF debugging socket on Steam restart.
      extraPackages = [
        pkgs.lsof
        pkgs.gdb
      ];
    };
  };

  # ── Gaming system services (Steam, gamemode, gamescope) ────────────
  # desktop = false drops the desktop Steam extras: gamemode, the NixOS
  # gamescope module, the 8BitDo udev rules and SteamTinkerLaunch. Jovian
  # supplies gamescope with cap_sys_nice, an unfiltered hidraw uaccess rule,
  # and its own performance path.
  #
  # This is the NixOS half of the option. home.nix sets the Home Manager half
  # separately: the two module classes are independent namespaces, so the flag
  # does not carry across on its own.
  gaming = {
    enable = true;
    desktop = false;
  };

  # ── Tailscale mesh VPN (no exit node) ──────────────────────────────
  modules.tailscale = {
    enable = true;
    operator = "ammar";
    useExitNode = null;
  };

  # ── Theoden game archive, read-only ────────────────────────────────
  # Written host-locally rather than via modules/nixos/nfs-client.nix so the
  # shared module keeps its current behaviour for the other hosts. The module
  # hardcodes its mount flags and exposes no read-only option.
  #
  # systemd.mounts, not fileSystems: the automount units fileSystems
  # generates do not support reload, which rolls back deploy-rs activations.
  boot = {
    # The fork's steammachine/kernel.nix still points at the pre-jovianPackages
    # name; drop this once it uses pkgs.jovianPackages.linuxPackages itself.
    kernelPackages = pkgs.jovianPackages.linuxPackages or pkgs.linuxPackages_jovian;
    supportedFilesystems = [ "nfs" ];
  };

  systemd = {
    mounts = [
      {
        what = "theoden.lan:/";
        where = "/mnt/storage";
        type = "nfs";
        options = "nfsvers=4.2,acl,ro";
      }
    ];

    automounts = [
      {
        where = "/mnt/storage";
        automountConfig = {
          TimeoutIdleSec = "600";
        };
        wantedBy = [ "multi-user.target" ];
      }
    ];

    services = {
      # Decky Loader injects its UI through Steam's CEF remote debugging, which
      # Jovian leaves off. Create the flag file before Steam starts.
      steam-cef-debug = {
        description = "Enable Steam CEF debugging for Decky Loader";
        serviceConfig = {
          Type = "oneshot";
          User = config.jovian.steam.user;
          ExecStart = "/bin/sh -c 'mkdir -p ~/.steam/steam && touch ~/.steam/steam/.cef-enable-remote-debugging'";
        };
        wantedBy = [ "multi-user.target" ];
        before = [ "display-manager.service" ];
      };

      # Tender: RomM library, downloads and save sync inside Steam. Decky has no
      # declarative plugin option, so replace the plugin directory on each start.
      # Copied, not symlinked, because Decky changes plugin ownership. Tender's
      # own settings and login live outside this directory and are untouched.
      decky-loader.preStart =
        let
          src = pkgs.fetchurl {
            url = "https://github.com/danielcopper/romm-tender/releases/download/tender-v0.33.1/Tender.zip";
            hash = "sha256-jhjvDDxrTKcUcgUDGUHagPesvB6tPA1Y6Yt0LKwNx38=";
          };
          # Not fetchzip: the archive lists README.md twice, so plain unzip
          # stops to ask about overwriting. -o answers yes.
          tender = pkgs.runCommandLocal "decky-tender-0.33.1" { nativeBuildInputs = [ pkgs.unzip ]; } ''
            unzip -oq ${src}
            mv romm-tender $out
          '';
        in
        lib.mkAfter ''
          plugins=${config.jovian.decky-loader.stateDir}/plugins
          mkdir -p "$plugins"
          rm -rf "$plugins/romm-tender"
          cp -r ${tender} "$plugins/romm-tender"
          chmod -R u+w "$plugins/romm-tender"
          chown -R ${config.jovian.decky-loader.user}: "$plugins"
        '';

      # This host is wired and never needs WiFi, and its radio shares an antenna
      # with Bluetooth. NetworkManager scans for networks even while
      # disconnected, and that 2.4 GHz traffic competes with the controller link.
      #
      # Measured here: dropping the radio took Bluetooth packet loss on a Pro
      # Controller from ~3.2 to ~1.5 dropped IMU reports per minute, and cut the
      # report gap from 15 ms to 11 ms.
      #
      # The ceiling is neighbour congestion — several access points at signal
      # 90-95 on 2.4 GHz — and no setting here changes that.
      wifi-radio-off = {
        description = "Keep the WiFi radio off (Bluetooth shares its antenna)";
        wantedBy = [ "multi-user.target" ];
        after = [ "NetworkManager.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${lib.getBin pkgs.util-linux}/bin/rfkill block wifi";
        };
      };
    };

    # drkonqi ships drkonqi-coredump-processor@.service with
    # `WantedBy=systemd-coredump@.service`, so every crash pulls it in. It
    # expects a KDE Plasma session socket to report to, but Gaming Mode is a
    # gamescope session, so the socket never connects and it aborts with
    # `QLocalSocket::UnconnectedState`. Its own SIGABRT is itself a coredump,
    # which pulls it in again — a self-feeding loop that produced over 15,000
    # coredumps at roughly 10 per second on first boot.
    #
    # NixOS owns /etc/systemd/system for unit files, so `systemctl mask` cannot
    # be used; suppressedSystemUnits is the declarative equivalent.
    suppressedSystemUnits = [ "drkonqi-coredump-processor@.service" ];

  };

  # ── KDE Plasma 6 for Desktop Mode ──────────────────────────────────
  services = {
    desktopManager.plasma6.enable = true;
    pipewire = {
      alsa.support32Bit = true;
      # Jovian's pipewire fork lags libcamera's API and breaks on bumps; no camera here.
      package = lib.mkForce (
        pkgs.jovianPackages.pipewire.overrideAttrs (old: {
          mesonFlags = map (
            f: if f == "-Dlibcamera=enabled" then "-Dlibcamera=disabled" else f
          ) old.mesonFlags;
        })
      );
    };

    # The Steam Machine's Bluetooth radio is an integrated Valve USB device
    # (28de:1401). btusb enables USB autosuspend by default and this adapter
    # genuinely sleeps: one boot showed it suspended 3,238,298 ms against
    # 4,053,263 ms active. Waking it mid-session tears down the radio link
    # ("Bluetooth: hci0: ACL packet for unknown connection handle 2"), which
    # made an external controller drop and re-pair every few minutes.
    #
    # The Steam Controller's own puck arrives with power/control already "on",
    # which is why it was never affected. Nothing declarative sets that, so pin
    # the Bluetooth radio here rather than relying on the same accident.
    udev = {
      extraRules = ''
        ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="28de", ATTR{idProduct}=="1401", TEST=="power/control", ATTR{power/control}="on"
      '';
    };
  };

  # ── Programs ──────────────────────────────────────────────────────
  programs = {
    # Jovian supplies its own gamescope session through jovian.steam.
    gamescope.enable = lib.mkForce false;

    # SSH known hosts for LAN
    ssh.knownHosts = {
      "theoden.lan".publicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINAzH8WouJOjPIrJH3ngAxWaSEw6YLDREAbFxIgr7mjX";
      "boromir.lan".publicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEsPlw7G8qNx5esED6AHc6EQhZk0nuLxfwh1IlZ1k5Nb";
    };
  };

  # ── Hardware ───────────────────────────────────────────────────────
  hardware = {
    enableRedistributableFirmware = true;
    cpu.amd.updateMicrocode = true;

    # Unmerged bluez/bluez#2480: Valve SteamOS patch for the Switch Pro
    # Controller interrupt socket (057e:2009) only. Daemon-only (btio in
    # bluetoothd, no libbluetooth ABI) so stock pkgs.bluez reverse deps stay
    # valid. Fetched from Valve's source archive, not vendored.
    bluetooth.package = pkgs.bluez.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        (pkgs.runCommand "bluez-nintendo-force-active.patch"
          {
            src = pkgs.fetchurl {
              url = "https://steamdeck-packages.steamos.cloud/archlinux-mirror/sources/holo-3.8/bluez-5.83-1.4.src.tar.gz";
              hash = "sha256-f+LwtPDnNy9/Xp2tRm+Om2/P6euLmIG6Qpbsb91LUgc=";
            };
            nativeBuildInputs = [
              pkgs.gnutar
              pkgs.gzip
            ];
          }
          ''
            tar -xOf "$src" \
              bluez/0024-Modify-Nintendo-gamepad-abnormal-disconnect-during-use.patch > "$out"
          ''
        )
      ];
    });
  };

  # ── User ───────────────────────────────────────────────────────────
  users.users.ammar = {
    extraGroups = [
      "wheel"
      "video"
      "audio"
    ];
  };

  # ── Managed Home Manager — one deploy covers system and user ───────
  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    extraSpecialArgs = { inherit inputs pkgs-stable; };
    users.ammar = import ./home.nix;
  };

  # ── Secrets ────────────────────────────────────────────────────────
  # Uses the age key from the home directory, like the workstations.
  # Copy it to /home/ammar/.config/sops/age/keys.txt after install.
  sops = {
    age.keyFile = "/home/ammar/.config/sops/age/keys.txt";
    secrets.tailscale_authkey = { };
  };

  # ── Networking ─────────────────────────────────────────────────────
  networking = {
    hostName = "steammachine";
    # Jovian and the Steam UI expect NetworkManager.
    networkmanager.enable = true;

    # The machine sleeps on a power-button event (steamos-powerbuttond, Deck
    # semantics), and while in s2idle it answers no ARP and drops off
    # Tailscale, so it becomes unadministrable until something local wakes it.
    #
    # enp5s0 reports `Supports Wake-on: pumbg` with `Wake-on: d`. The policy
    # default is [ "magic" ], i.e. the magic packet that `wakeonlan` sends:
    #   wakeonlan 90:82:c3:39:05:81
    interfaces.enp5s0.wakeOnLan.enable = true;
  };

  # ethtool is not in the base profile, and it is how you confirm the above
  # worked: `ethtool enp5s0` should report `Wake-on: g`. It writes a systemd
  # .link, so it takes effect when the device appears, not live.
  environment.systemPackages = [ pkgs.ethtool ];

  # The user has no password, so a locked Plasma session cannot be unlocked
  # locally. Never lock on idle or resume.
  environment.etc."xdg/kscreenlockerrc".text = ''
    [Daemon]
    Autolock=false
    LockOnResume=false
  '';

  # ── Bootloader ─────────────────────────────────────────────────────
  # GRUB on the removable path, matching hosts/steamdeck.
  #
  # efibootmgr on the machine shows no explicit OS boot entry — only
  # Boot0001, an {auto_created_boot_option} for the NVMe, which the firmware
  # resolves by scanning for \EFI\BOOT\BOOTX64.EFI. An NVRAM-only install
  # would leave the machine unable to boot.
  boot.loader = {
    grub = {
      enable = true;
      efiSupport = true;
      device = "nodev";
      efiInstallAsRemovable = true;
    };
  };

  system.stateVersion = "25.11";
}
