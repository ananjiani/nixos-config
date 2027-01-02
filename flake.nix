{
  # Public binary caches for CI workers and hosts (LAN/private caches stay out).
  nixConfig = {
    extra-substituters = [
      "https://nix-community.cachix.org"
      "https://doom-emacs-unstraightened.cachix.org"
      "https://hyprland.cachix.org"
      "https://claude-code.cachix.org"
      "https://cache.flox.dev"
      "https://pre-commit-hooks.cachix.org"
      "https://hermes-agent.cachix.org"
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "doom-emacs-unstraightened.cachix.org-1:O5oOlRPnmQEvVaFyuMTmthCEooHbrg54WgSLR07tmg4="
      "hyprland.cachix.org-1:a7pgxzMz7+chwVL3/pzj6jIBMioiJM7ypFP8PwtkuGc="
      "claude-code.cachix.org-1:YeXf2aNu7UTX8Vwrze0za1WEDS+4DuI2kVeWEE4fsRk="
      "flox-cache-public-1:7F4OyH7ZCnFhcze3fJdfyXYLQw/aV7GEed86nQ7IsOs="
      "pre-commit-hooks.cachix.org-1:Fh9gmh3LNW5ql37bCKCQ3UPE7AXrBVOeHLiuTJfV7Jo="
      "hermes-agent.cachix.org-1:jN3pjR50Mxi4SESKC/FIMNM6/LCosvPk2VUwzVvebzU="
    ];
  };

  inputs = {
    nixpkgs.url = "nixpkgs/nixos-25.11";
    nixpkgs-unstable.url = "nixpkgs/nixpkgs-unstable";
    home-manager = {
      url = "github:nix-community/home-manager/release-25.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager-unstable = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    stylix.url = "github:nix-community/stylix";
    nix-warcraft = {
      url = "github:raccube/nix-warcraft";
      inputs.nixpkgs.follows = "nixpkgs";
      # Only read by the protonPackage default, which gaming.nix overrides.
      inputs.proton-ge-nix.follows = "";
    };
    # Linux WoW launcher; gaming.nix patches it to leave nix-warcraft's addons alone.
    lightforge = {
      url = "github:LightforgeProject/lightforge";
      # Unstable, like the desktop: on stable's older glibc, Mesa's Vulkan driver
      # fails to load and the GUI falls back to glitchy CPU rendering.
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    emacs-overlay.url = "github:nix-community/emacs-overlay";
    doom-config = {
      url = "github:ananjiani/doom-emacs";
      flake = false;
    };
    nix-doom-emacs-unstraightened = {
      url = "github:marienz/nix-doom-emacs-unstraightened";
      inputs.doomdir.follows = "doom-config";
      inputs.nixpkgs.follows = "";
    };
    nix-vscode-extensions.url = "github:nix-community/nix-vscode-extensions";
    sops-nix.url = "github:Mic92/sops-nix";
    xremap.url = "github:xremap/nix-flake";
    waybar.url = "github:alexays/waybar";
    nix-std.url = "github:chessai/nix-std";
    nixos-hardware.url = "github:NixOS/nixos-hardware/master";
    claude-desktop = {
      url = "github:k3d3/claude-desktop-linux-flake/b2b040cb68231d2118906507d9cc8fd181ca6308";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    claude-code.url = "github:sadjow/claude-code-nix?ref=v2.1.356"; # pinned: native Bun package + localhost cache-fix reverse proxy (see modules/home/dev/claude-code.nix). Preload unsupported on native binary.
    # AI coding-agent package collection (pi, omp, codex, opencode, …).
    # No `follows` — their README warns against following a stable nixpkgs,
    # and their pinned nixpkgs-unstable gives us cache hits from
    # nix-community.cachix.org (already trusted in hosts/_profiles/base.nix).
    llm-agents.url = "github:numtide/llm-agents.nix";
    whisper-dictation.url = "github:ananjiani/whisper-dictation";
    # No follows — upstream pins its own nixpkgs + rust-overlay.
    herdr.url = "github:ogulcancelik/herdr";
    herdr-hud = {
      url = "github:ananjiani/herdr-hud-quickshell";
      inputs = {
        nixpkgs.follows = "nixpkgs-unstable";
        home-manager.follows = "home-manager-unstable";
        niri.follows = "niri";
      };
    };
    git-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    nixarr = {
      url = "github:rasmus-kirk/nixarr";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs-unstable";
    };
    import-tree.url = "github:vic/import-tree";
    flake-aspects.url = "github:vic/flake-aspects";
    thunderbird-user-js = {
      url = "github:HorlogeSkynet/thunderbird-user.js";
      flake = false;
    };
    chaotic.url = "github:chaotic-cx/nyx/nyxpkgs-unstable";
    # Steam Machine (Valve "fremont") support. Unmerged upstream as PR #584, so
    # this tracks the author's fork branch; flake.lock records the exact commit.
    # Update deliberately with:
    #   nix flake lock --update-input jovian-fremont
    #
    # If that branch is deleted once the PR merges or closes, this input 404s
    # and the flake stops evaluating. That is the trigger to move to released
    # Jovian. Only hosts/steammachine imports it; steamdeck stays on chaotic.
    jovian-fremont.url = "github:duckysocks22/Jovian-NixOS/development";
    nixos-avf = {
      url = "github:nix-community/nixos-avf";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    comin = {
      url = "github:nlewo/comin";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    attic = {
      url = "github:zhaofengli/attic";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    buildbot-nix = {
      url = "github:nix-community/buildbot-nix";
    };
    quadlet-nix.url = "github:SEIAROTg/quadlet-nix";
    mkdocs-flake = {
      url = "github:applicative-systems/mkdocs-flake";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    niri = {
      url = "github:sodiboo/niri-flake";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    # Hermes Agent (Tier 2 Nix support) — keep upstream pins, no follows.
    # eaf10c7e78 is the first rev that ships hermes_state_holders in py-modules.
    hermes-agent.url = "github:NousResearch/hermes-agent/bf53ff00a7360826ec2c9e2949533160068a8fc8";
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-unstable,
      home-manager-unstable,
      nix-std,
      flake-parts,
      deploy-rs,
      ...
    }@inputs:
    let
      # System configuration
      system = "x86_64-linux";
      inherit (nixpkgs-unstable) lib;
      std = nix-std.lib;

      # Package sets
      pkgs = import nixpkgs-unstable {
        inherit system;
        config.allowUnfree = true;
      };

      pkgs-stable = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
      };

      # Special arguments passed to all configurations
      specialArgs = { inherit inputs pkgs-stable; };
      extraSpecialArgs = { inherit inputs std pkgs-stable; };

      # Dendritic modules using flake-parts with import-tree and flake-aspects
      dendriticFlake = flake-parts.lib.mkFlake { inherit inputs; } {
        systems = [
          system
          "aarch64-linux"
        ];
        imports = [
          inputs.flake-aspects.flakeModule
          (inputs.import-tree ./modules/dendritic)
        ];
      };

      # Separate documentation flake (decoupled from dendritic modules)
      documentationFlake = flake-parts.lib.mkFlake { inherit inputs; } {
        systems = [
          system
          "aarch64-linux"
        ];
        imports = [ inputs.mkdocs-flake.flakeModules.default ];
        perSystem = _: {
          documentation.mkdocs-root = ./docs;
        };
      };
    in
    {
      # Expose dendritic modules for consumption (underscore prefix hides from flake output warnings)
      _modules = dendriticFlake.modules or { };

      # NixOS system configurations
      nixosConfigurations = {
        # Desktop system
        ammars-pc = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/desktop/configuration.nix
            inputs.sops-nix.nixosModules.sops
            # brave-origin overlay (remove when https://github.com/NixOS/nixpkgs/pull/511131 merges)
            # niri-hdr: experimental dividebysandwich HDR fork (remove when upstream lands)
            {
              nixpkgs.overlays = [
                (final: _prev: {
                  brave-origin = final.callPackage ./pkgs/brave-origin/package.nix { };
                  niri-hdr = final.callPackage ./pkgs/niri-hdr/package.nix { };
                })
              ];
            }
            # Import dendritic moondeck NixOS module
            (
              if self._modules ? nixos && self._modules.nixos ? moondeck then
                self._modules.nixos.moondeck
              else
                { }
            )
            # Import dendritic opendeck NixOS module
            (
              if self._modules ? nixos && self._modules.nixos ? opendeck then
                self._modules.nixos.opendeck
              else
                { }
            )
            # Import dendritic brave NixOS module
            (if self._modules ? nixos && self._modules.nixos ? brave then self._modules.nixos.brave else { })
            # Import dendritic gaming NixOS module
            (if self._modules ? nixos && self._modules.nixos ? gaming then self._modules.nixos.gaming else { })
            # Import dendritic desktop NixOS module
            (
              if self._modules ? nixos && self._modules.nixos ? desktop then self._modules.nixos.desktop else { }
            )
          ];
        };

        # Framework 13 laptop
        framework13 = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/framework13/configuration.nix
            inputs.nixos-hardware.nixosModules.framework-13-7040-amd
            inputs.sops-nix.nixosModules.sops
            # brave-origin overlay (remove when https://github.com/NixOS/nixpkgs/pull/511131 merges)
            {
              nixpkgs.overlays = [
                (final: _prev: { brave-origin = final.callPackage ./pkgs/brave-origin/package.nix { }; })
              ];
            }
            # Import dendritic brave NixOS module
            (if self._modules ? nixos && self._modules.nixos ? brave then self._modules.nixos.brave else { })
            # Import dendritic gaming NixOS module
            (if self._modules ? nixos && self._modules.nixos ? gaming then self._modules.nixos.gaming else { })
            # Import dendritic desktop NixOS module
            (
              if self._modules ? nixos && self._modules.nixos ? desktop then self._modules.nixos.desktop else { }
            )
          ];
        };

        # ISO image for installation
        iso = lib.nixosSystem {
          inherit system specialArgs;
          modules = [ ./hosts/iso/configuration.nix ];
        };

        # Boromir - Proxmox VM
        boromir = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/servers/boromir/configuration.nix
            inputs.sops-nix.nixosModules.sops
            inputs.disko.nixosModules.disko
          ];
        };

        # Samwise - Zigbee2MQTT Server (Proxmox VM on the-shire)
        samwise = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/servers/samwise/configuration.nix
            inputs.sops-nix.nixosModules.sops
            inputs.disko.nixosModules.disko
          ];
        };

        # Aragorn - Devbox / command center (Proxmox VM on gondor)
        aragorn = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/servers/aragorn/configuration.nix
            inputs.sops-nix.nixosModules.sops
            inputs.disko.nixosModules.disko
            inputs.hermes-agent.nixosModules.default
            { home-manager.sharedModules = [ self._modules.homeManager.doom-emacs ]; }
            # Overlays for the dev/agent home modules (servers use the HM
            # NixOS module with global pkgs, so these must be system-level)
            {
              nixpkgs.overlays = [
                inputs.claude-code.overlays.default
                inputs.llm-agents.overlays.shared-nixpkgs
              ];
            }
          ];
        };

        # Denethor - Work VM (Proxmox VM on gondor, isolated Work VLAN 30)
        denethor = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/servers/denethor/configuration.nix
            inputs.disko.nixosModules.disko
            inputs.sops-nix.nixosModules.sops
            { home-manager.sharedModules = [ self._modules.homeManager.doom-emacs ]; }
            # Overlays for agent packages; portable HM is embedded in the host module
            {
              nixpkgs.overlays = [
                inputs.claude-code.overlays.default
                inputs.llm-agents.overlays.shared-nixpkgs
              ];
            }
          ];
        };

        # Theoden - k3s Server + CI/CD (Proxmox VM on rohan)
        theoden = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/servers/theoden/configuration.nix
            inputs.sops-nix.nixosModules.sops
            inputs.disko.nixosModules.disko
            inputs.attic.nixosModules.atticd
            inputs.buildbot-nix.nixosModules.buildbot-master
            inputs.buildbot-nix.nixosModules.buildbot-worker
          ];
        };

        # Rivendell - HTPC (Intel N100 bare metal)
        rivendell = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/servers/rivendell/configuration.nix
            inputs.sops-nix.nixosModules.sops
            inputs.disko.nixosModules.disko
            # Dendritic kodi NixOS module (SOPS secret injection)
            (if self._modules ? nixos && self._modules.nixos ? kodi then self._modules.nixos.kodi else { })
            # Dendritic kodi HM module (advancedsettings.xml) — via sharedModules
            (
              if self._modules ? homeManager && self._modules.homeManager ? kodi then
                {
                  home-manager.sharedModules = [ self._modules.homeManager.kodi ];
                }
              else
                { }
            )
          ];
        };

        # Steam Deck — Jovian NixOS handheld
        steamdeck = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/steamdeck/configuration.nix
            inputs.sops-nix.nixosModules.sops
            inputs.disko.nixosModules.disko
            # brave-origin overlay (remove when nixpkgs PR #511131 merges)
            {
              nixpkgs.overlays = [
                (final: _prev: { brave-origin = final.callPackage ./pkgs/brave-origin/package.nix { }; })
              ];
            }
            # Import dendritic brave NixOS module
            (if self._modules ? nixos && self._modules.nixos ? brave then self._modules.nixos.brave else { })
            # Import dendritic gaming NixOS module
            (if self._modules ? nixos && self._modules.nixos ? gaming then self._modules.nixos.gaming else { })
            # Import dendritic gaming HM module (Ludusavi, Syncthing, MangoHUD, etc.)
            (
              if self._modules ? homeManager && self._modules.homeManager ? gaming then
                {
                  home-manager.sharedModules = [ self._modules.homeManager.gaming ];
                }
              else
                { }
            )
          ];
        };

        # Steam Machine — Jovian NixOS on Valve "fremont" hardware
        #
        # Unlike steamdeck this does not import chaotic. The Jovian overlay
        # comes from the pinned jovian-fremont input and is applied by Jovian's
        # own modules/jovian/overlay.nix, so the host must not set
        # nixpkgs.overlays itself.
        steammachine = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/steammachine/configuration.nix
            inputs.sops-nix.nixosModules.sops
            inputs.disko.nixosModules.disko
            # Import dendritic gaming NixOS module
            (if self._modules ? nixos && self._modules.nixos ? gaming then self._modules.nixos.gaming else { })
            # Import dendritic gaming HM module (Ludusavi, Syncthing, MangoHUD, etc.)
            (
              if self._modules ? homeManager && self._modules.homeManager ? gaming then
                {
                  home-manager.sharedModules = [ self._modules.homeManager.gaming ];
                }
              else
                { }
            )
          ];
        };

        # Minas-tirith - Hetzner VPS (OpenBao secrets manager)
        erebor = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/servers/erebor/configuration.nix
            inputs.sops-nix.nixosModules.sops
            inputs.disko.nixosModules.disko
          ];
        };

        # wsl-work - NixOS-WSL (work laptop under Windows)
        wsl-work = lib.nixosSystem {
          inherit system specialArgs;
          modules = [
            ./hosts/wsl-work/configuration.nix
            inputs.nixos-wsl.nixosModules.default
          ];
        };

      };

      # deploy-rs deployment configuration
      deploy.nodes = {
        ammars-pc = {
          hostname = "ammars-pc.lan";
          # systemd-boot syncs /boot, which waits behind writeback of the freshly
          # copied closure on the slow root SSD; that took ~5 min (default: 4).
          activationTimeout = 900;
          profilesOrder = [
            "system"
            "home"
          ];
          profiles = {
            system = {
              user = "root";
              sshUser = "root";
              path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.ammars-pc;
            };
            home = {
              user = "ammar";
              sshUser = "root";
              path = deploy-rs.lib.x86_64-linux.activate.home-manager self.homeConfigurations."ammar@ammars-pc";
            };
          };
        };
        framework13 = {
          hostname = "framework13";
          profilesOrder = [
            "system"
            "home"
          ];
          profiles = {
            system = {
              user = "root";
              sshUser = "root";
              path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.framework13;
            };
            home = {
              user = "ammar";
              sshUser = "root";
              path = deploy-rs.lib.x86_64-linux.activate.home-manager self.homeConfigurations."ammar@framework13";
            };
          };
        };
        boromir = {
          hostname = "boromir.lan";
          profiles.system = {
            user = "root";
            sshUser = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.boromir;
          };
        };
        samwise = {
          hostname = "samwise.lan";
          profiles.system = {
            user = "root";
            sshUser = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.samwise;
          };
        };
        aragorn = {
          hostname = "aragorn.lan";
          profiles.system = {
            user = "root";
            sshUser = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.aragorn;
          };
        };
        denethor = {
          hostname = "denethor.lan";
          profiles.system = {
            user = "root";
            sshUser = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.denethor;
          };
        };
        theoden = {
          hostname = "theoden.lan";
          profiles.system = {
            user = "root";
            sshUser = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.theoden;
          };
        };
        rivendell = {
          hostname = "rivendell.lan";
          profiles.system = {
            user = "root";
            sshUser = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.rivendell;
          };
        };
        erebor = {
          hostname = "91.99.82.115"; # Hetzner public IP (VPS, not on LAN)
          profiles.system = {
            user = "root";
            sshUser = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.erebor;
          };
        };
      };

      # Home Manager configurations with automatic hostname detection
      homeConfigurations =
        let
          mkHomeConfig =
            hostPath:
            home-manager-unstable.lib.homeManagerConfiguration {
              inherit pkgs extraSpecialArgs;

              modules = [
                # Apply overlays
                {
                  nixpkgs.overlays = [
                    inputs.emacs-overlay.overlay
                    inputs.nix-vscode-extensions.overlays.default
                    inputs.claude-code.overlays.default
                    inputs.llm-agents.overlays.shared-nixpkgs
                    # niri-hdr: experimental HDR fork (desktop only; package unused elsewhere)
                    # brave-origin: overlay until nixpkgs PR #511131 merges
                    (final: _prev: {
                      brave-origin = final.callPackage ./pkgs/brave-origin/package.nix { };
                      niri-hdr = final.callPackage ./pkgs/niri-hdr/package.nix { };
                    })
                  ];
                }

                # Import dendritic crypto module
                (
                  if self._modules ? homeManager && self._modules.homeManager ? crypto then
                    self._modules.homeManager.crypto
                  else
                    { }
                )

                # Import dendritic email module
                (
                  if self._modules ? homeManager && self._modules.homeManager ? email then
                    self._modules.homeManager.email
                  else
                    { }
                )

                # Import dendritic moondeck module
                (
                  if self._modules ? homeManager && self._modules.homeManager ? moondeck then
                    self._modules.homeManager.moondeck
                  else
                    { }
                )

                # Import dendritic opendeck module
                (
                  if self._modules ? homeManager && self._modules.homeManager ? opendeck then
                    self._modules.homeManager.opendeck
                  else
                    { }
                )

                # Import dendritic doom-emacs module
                (
                  if self._modules ? homeManager && self._modules.homeManager ? doom-emacs then
                    self._modules.homeManager.doom-emacs
                  else
                    { }
                )

                # Import dendritic gaming module
                (
                  if self._modules ? homeManager && self._modules.homeManager ? gaming then
                    self._modules.homeManager.gaming
                  else
                    { }
                )

                # Import dendritic desktop module
                (
                  if self._modules ? homeManager && self._modules.homeManager ? desktop then
                    self._modules.homeManager.desktop
                  else
                    { }
                )

                # Load host-specific home configuration
                hostPath
              ];
            };
        in
        {
          # Automatic hostname detection: home-manager looks for $USER@$HOSTNAME then $USER
          "ammar@ammars-pc" = mkHomeConfig ./hosts/desktop/home.nix;
          "ammar@framework13" = mkHomeConfig ./hosts/framework13/home.nix;

          # Pixel 9 (Debian AVF with Nix) - aarch64-linux
          "ammar@pixel9" =
            let
              pkgs-aarch64 = import nixpkgs-unstable {
                system = "aarch64-linux";
                config.allowUnfree = true;
              };
              pkgs-stable-aarch64 = import nixpkgs {
                system = "aarch64-linux";
                config.allowUnfree = true;
              };
            in
            home-manager-unstable.lib.homeManagerConfiguration {
              pkgs = pkgs-aarch64;
              extraSpecialArgs = {
                inherit inputs std;
                pkgs-stable = pkgs-stable-aarch64;
              };
              modules = [
                { nixpkgs.overlays = [ inputs.emacs-overlay.overlay ]; }
                (
                  if self._modules ? homeManager && self._modules.homeManager ? doom-emacs then
                    self._modules.homeManager.doom-emacs
                  else
                    { }
                )
                ./hosts/pixel9/home.nix
              ];
            };
        };

      # Pre-commit hooks and deploy-rs checks
      checks.${system} = {
        # NixOS system builds (for CI caching)
        nixos-ammars-pc = self.nixosConfigurations.ammars-pc.config.system.build.toplevel;
        nixos-framework13 = self.nixosConfigurations.framework13.config.system.build.toplevel;

        # Server NixOS builds (includes home-manager, cached for deploy-rs checks)
        nixos-boromir = self.nixosConfigurations.boromir.config.system.build.toplevel;
        nixos-samwise = self.nixosConfigurations.samwise.config.system.build.toplevel;
        nixos-aragorn = self.nixosConfigurations.aragorn.config.system.build.toplevel;
        nixos-denethor = self.nixosConfigurations.denethor.config.system.build.toplevel;
        nixos-theoden = self.nixosConfigurations.theoden.config.system.build.toplevel;
        nixos-rivendell = self.nixosConfigurations.rivendell.config.system.build.toplevel;
        nixos-erebor = self.nixosConfigurations.erebor.config.system.build.toplevel;
        nixos-steamdeck = self.nixosConfigurations.steamdeck.config.system.build.toplevel;
        nixos-steammachine = self.nixosConfigurations.steammachine.config.system.build.toplevel;
        nixos-wsl-work = self.nixosConfigurations.wsl-work.config.system.build.toplevel;

        # Home Manager builds (for CI caching)
        home-ammars-pc = self.homeConfigurations."ammar@ammars-pc".activationPackage;
        home-framework13 = self.homeConfigurations."ammar@framework13".activationPackage;

        # Documentation (validates mkdocs build pre-merge, cached for Codeberg Pages deploy)
        docs = self.packages.${system}.documentation;

        # DevShell (cached in Attic for faster `nix develop` across machines)
        devshell = self.devShells.${system}.default;

        wow-addons-tests =
          let
            syndicator = builtins.head (
              builtins.filter (
                p: (p.pname or "") == "Syndicator"
              ) self.homeConfigurations."ammar@ammars-pc".config.programs.wow.versions.forever.addonPackages
            );
            cooldownManager = builtins.head (
              builtins.filter (
                p: (p.name or "") == "wow-cooldown-manager-centered"
              ) self.homeConfigurations."ammar@ammars-pc".config.programs.wow.versions.forever.addonPackages
            );
            questLog = builtins.head (
              builtins.filter (
                p: (p.name or "") == "wow-forever-quest-log"
              ) self.homeConfigurations."ammar@ammars-pc".config.programs.wow.versions.forever.addonPackages
            );
          in
          pkgs.runCommand "wow-addons-tests" { } ''
            PATH=${
              pkgs.lib.makeBinPath (
                with pkgs;
                [
                  git
                  procps
                  util-linux
                ]
              )
            }:$PATH bash ${./pkgs/wow-wtf-sync/test.sh} ${./pkgs/wow-wtf-sync/wow-wtf-sync.sh}
            ${pkgs.python3}/bin/python3 ${./pkgs/wow-wtf-sync/test_addons.py} ${./pkgs/wow-wtf-sync/addons.py}
            ${pkgs.python3}/bin/python3 ${./pkgs/wow-addons/test.py} ${./scripts/cf-forever-latest} ${./pkgs/wow-addons/unpack.py}
            ${pkgs.python3}/bin/python3 ${./pkgs/lightforge/set-config.py} --self-test
            ${pkgs.lua5_1}/bin/luac -p ${syndicator}/Syndicator/Search/CheckItem.lua
            ${pkgs.lua5_1}/bin/luac -p ${./modules/dendritic/wow-addons/QuestChain/QuestChain.lua} ${questLog}/ForeverQuestLog/Actions.lua
            ${pkgs.lua5_1}/bin/lua ${./tests/questchain.lua} ${./modules/dendritic/wow-addons/QuestChain/QuestChain.lua} ${questLog}/ForeverQuestLog/Actions.lua
            ${pkgs.lua5_1}/bin/lua ${./tests/potion-or-food.lua} ${./modules/dendritic/wow-addons/PotionOrFood/PotionOrFood.lua}
            ${pkgs.lua5_1}/bin/lua ${./tests/swingqueue.lua} ${./modules/dendritic/wow-addons/SwingQueue/SwingQueue.lua}
            ${pkgs.lua5_1}/bin/lua ${./tests/cmc-m6-keybinds.lua} ${cooldownManager}/CooldownManagerCentered/modules/keybinds.lua
            ${pkgs.lua5_1}/bin/lua ${./tests/laststance.lua} ${./modules/dendritic/wow-addons/LastStance/LastStance.lua}
            ${pkgs.lua5_1}/bin/lua ${./tests/itemtree-search.lua} ${./modules/dendritic/wow-addons/ItemTreeSearch/ItemTreeSearch.lua} ${syndicator}/Syndicator/Search/CheckItem.lua
            ${pkgs.python3}/bin/python3 - ${pkgs.writeShellScript "syndicator-keyword-patch" syndicator.postFixup} ${syndicator}/Syndicator/Search/CheckItem.lua <<'PY'
            import os
            from pathlib import Path
            import subprocess
            import sys
            import tempfile

            patch, source = sys.argv[1:]
            original = Path(source).read_text().split("-- local patch (nix):")[0]
            for anchor in (
                "local function AddKeywordDirect(keyword, check, group)",
                "local sortedKeywords = {}",
                "function addonTable.Search.RebuildKeywordList()",
                "function addonTable.Search.ClearCache()",
                "Syndicator.Search.ClearCache = addonTable.Search.ClearCache",
                "  for key in pairs(KEYWORDS_TO_CHECK) do",
            ):
                with tempfile.TemporaryDirectory() as out:
                    target = Path(out) / "Syndicator/Search/CheckItem.lua"
                    target.parent.mkdir(parents=True)
                    target.write_text(original.replace(anchor, "-- missing anchor", 1))
                    result = subprocess.run([patch], env={**os.environ, "out": out}, capture_output=True, text=True)
                    assert result.returncode != 0 and "Syndicator keyword patch: missing" in result.stderr, (anchor, result)
            print("Syndicator patch rejects all six missing anchors")
            PY
            touch "$out"
          '';

        comin-ci-gate-tests =
          pkgs.runCommand "comin-ci-gate-tests"
            {
              nativeBuildInputs = [ pkgs.python3 ];
            }
            ''
              mkdir tests
              cp ${./modules/nixos/comin-ci-gate.py} comin-ci-gate.py
              cp ${./modules/nixos/tests/test-comin-ci-gate.py} tests/test-comin-ci-gate.py
              python3 tests/test-comin-ci-gate.py
              touch "$out"
            '';

        pre-commit-check = inputs.git-hooks.lib.${system}.run {
          src = ./.;
          hooks = {
            # First run formatters
            nixfmt.enable = true;

            # Then run linters/fixers
            deadnix = {
              enable = true;
              # Apply fixes automatically
              entry = "${pkgs.deadnix}/bin/deadnix --edit";
              pass_filenames = true;
              excludes = [ "_sources/.*\\.nix" ];
            };
            statix = {
              enable = true;
              # Note: statix doesn't support auto-fixing well in pre-commit
              # Consider running `statix fix` manually when needed
            };

            # Security scanning
            ripsecrets.enable = true;

            # # Custom vulnix hook for vulnerability scanning
            # vulnix = {
            #   enable = true;
            #   name = "vulnix";
            #   description = "Scan for security vulnerabilities in Nix dependencies";
            #   entry = "${pkgs.vulnix}/bin/vulnix --system";
            #   pass_filenames = false;
            #   files = "flake\\.lock$";
            # };

            # Git hygiene
            check-merge-conflicts.enable = true;
            check-added-large-files.enable = true;
            end-of-file-fixer.enable = true;
            trim-trailing-whitespace = {
              enable = true;
              # Unified patches use a single-space marker for blank context lines.
              excludes = [
                "^modules/home/dev/herdr/remote-file-paste\\.patch$"
                "^pkgs/lightforge/.*\\.patch$"
              ];
            };

            flake-checker.enable = true;

            # Terraform/OpenTofu
            terraform-format.enable = true;
            tflint.enable = true;

            # YAML linting (for K8s manifests)
            yamllint = {
              enable = true;
              settings.configPath = ".yamllint.yaml";
            };
          };
        };
      };

      # Packages from documentationFlake (mkdocs-flake) plus utilities
      packages.${system} = (documentationFlake.packages.${system} or { }) // {
        inherit (pkgs) attic-client;
      };

      # Apps from documentationFlake (mkdocs-flake watch-documentation)
      apps.${system} = documentationFlake.apps.${system} or { };

      # Development shell with pre-commit hooks and deploy-rs
      devShells.${system}.default = pkgs.mkShell {
        shellHook = self.checks.${system}.pre-commit-check.shellHook + ''
          export KUBECONFIG="$PWD/kubeconfig"
          export PATH="$PWD/scripts:$PATH"
        '';
        buildInputs = self.checks.${system}.pre-commit-check.enabledPackages ++ [
          pkgs.opentofu
          pkgs.openbao
          pkgs.yq-go
          pkgs.curl
          pkgs.python3
          pkgs.ansible
          pkgs.kubectl
          pkgs.fluxcd
          pkgs.wakeonlan
          pkgs.nvfetcher
          deploy-rs.packages.${system}.default
        ];
      };
    };
}
