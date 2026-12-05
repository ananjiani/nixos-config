# Theoden - k3s Server Node + Storage + CI/CD + Immich (Proxmox VM on rohan)
#
# Part of the k3s HA cluster (joins via boromir).
# Also serves as NFS storage server (migrated from faramir).
# Runs Attic binary cache, Buildbot-nix CI/CD, and Immich photo management.
# Immich ML offloaded to rohan (Proxmox host) with GPU acceleration.
{
  inputs,
  pkgs,
  pkgs-stable,
  config,
  lib,
  ...
}:

let
  # Shared Syncthing device IDs, minus this host, which must not be declared as
  # its own peer. See lib/syncthing-hosts.nix.
  syncthingPeers = builtins.removeAttrs (import ../../../lib/syncthing-hosts.nix) [ "theoden" ];

  # Fixed package scope; see ./buildbot-packages.nix. Assign these before
  # consumers so upstream's "${pkgs.path}" defaults are never forced.
  fixedBuildbotPackages = pkgs.callPackage ./buildbot-packages.nix { inherit inputs; };

  # buildbot-prometheus: Exposes Buildbot metrics for Prometheus scraping.
  # Uses the same Python interpreter as buildbot-nix to ensure compatibility.
  buildbotPackages = config.services.buildbot-nix.packages;

  # Local patch for buildbot-nix: make mark_status_failed race-safe so an
  # obsolete storm can't abort the build-stop transaction and leak worker
  # slots (CI deadlock root cause, 2026-07-02). Stopgap pending upstream fix.
  patchedBuildbotNix = buildbotPackages.buildbot-nix.overrideAttrs (old: {
    src = pkgs.applyPatches {
      inherit (old) src;
      patches = [
        ./patches/buildbot-nix-failed-status-upsert-race.patch
        ./patches/buildbot-nix-eval-timeout.patch
        ./patches/buildbot-nix-path-filter.patch
        ./patches/buildbot-nix-pin-eval-revision.patch
      ];
    };
  });

  patchedAtticClient = pkgs-stable.attic-client.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./patches/attic-watch-store-path.patch ];
  });

  # Remote/chroot stores can lack logical drv paths on the client filesystem.
  # Keep the output-name fallback and skip client-side derivation/cache reads.
  # nix-eval-jobs 2.35.4 resolves cache status separately; preserve notBuilt
  # there too so child Nix builds handle substitution in the dedicated store.
  patchedNixEvalJobs = pkgs.nix-eval-jobs.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./patches/nix-eval-jobs-remote-store.patch ];
  });

  # Dedicated chroot store for Buildbot. Host Nix/Comin stay on /nix/store.
  buildbotStoreRoot = "/mnt/disk1/buildbot-nix";
  buildbotBuildDir = "/mnt/disk1/buildbot-nix-build";
  buildbotStoreSocket = "${buildbotStoreRoot}/nix/var/nix/daemon-socket/socket";
  buildbotStoreUrl = "unix://${buildbotStoreSocket}?root=${buildbotStoreRoot}";

  buildbot-prometheus = buildbotPackages.python.pkgs.buildPythonPackage rec {
    pname = "buildbot-prometheus";
    version = "22.0.0";
    format = "wheel";
    src = pkgs.fetchurl {
      url = "https://files.pythonhosted.org/packages/9f/88/dfddd9927138e0c49c6a88eb7f7a9d64de11ef1a9a78b91abaca175eb73c/buildbot_prometheus-22.0.0-py3-none-any.whl";
      hash = "sha256-sM95bktdQiwgQ8+GARWq/qXESrMrJQQ5E6YLyflqO0A=";
    };
    dependencies = with buildbotPackages.python.pkgs; [
      (toPythonModule buildbotPackages.buildbot)
      prometheus-client
      twisted
    ];
    doCheck = false;
  };
in
{
  imports = [
    ../../_profiles/server/proxmox-disk-config.nix
    ./storage.nix
    ../../_profiles/server/configuration.nix
    ../../../modules/nixos/networking.nix
    inputs.quadlet-nix.nixosModules.quadlet
    ./romm.nix
    ./zot.nix
    ./paperless.nix
    ./jellyfin.nix
    ./rclone-webdav.nix
  ];

  # Buildbot evals fetch private flake inputs over SSH
  # as buildbot-worker. Key belongs to Forgejo user ammar, so all repos resolve.
  programs.ssh = {
    knownHosts."ssh.git.dimensiondoor.xyz".publicKey =
      "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQDlC+h+HatRDvIf7Pch5Ll9z4IHbsFK6yLY8ALIXNNIER+tWkmpipsr7ZTKF9eXwUeaYFwZvmb4ktyKXc2/CEmWPXO3D7+99fWOXPf0TNQrG68l2B4SkoEveTguezCSEpNuJWRo7U95yyvHJqBOT++G6cu08Lm7bvcSX/v7l8RbA7k3xNg9ipf+TOY5DwoTqbCasK/VysDhAw65RS/E2cuASVAgwIzCBuLzbfdIQ6y1GlJPAYWEmc0ni+hP7Ssrf+Iy4gTPy5nBRE0K2IV3WkckWmpSrtdCiJKkc94dMiRng0Fpyk+rTNXQLOBQAFZ/T5sIXI2/LhH3OxpwcczpuLUCF0GBuLyaVowVrGyPm6PNcteLFlMLzRVNjgXXjy7TM020YsyagzIqlU0Yjp4c9qnfJyQduye+ub0/kfcTE0y33N1fC9sYvlnSmYXC1rIw4VQgDTb/5BWkP+knjifLUeygrQWqXhNF5E2UHwu9h/UYTQiV5nau4XuagLyJAO39K/rJ6B+TFK/l59aDEnXWKsg/5dCfHP7SNux64OqjtWXW0uQ7LpL1wTe2zEu+dOH7D9+P/SV3JaEKrR1Em26ZxN3VKvlYPnOEYiVpFKbfyuS46Hrx+lUh/Z9xcwDoeuhuc6ikk3GSmMVSSV4f1wh4PqOMS/02QbVHin7CetK2MK8s9w=="; # pragma: allowlist secret (public host key)
    extraConfig = ''
      Match host ssh.git.dimensiondoor.xyz localuser buildbot-worker
        IdentityFile /run/secrets/forgejo_ssh_key
        IdentitiesOnly yes
    '';
  };

  networking = {
    hostName = "theoden";
    firewall = {
      allowedTCPPorts = [
        111 # rpcbind/portmapper
        2049 # nfs
        20048 # mountd
        2283 # Immich
        8080 # Attic binary cache
        8010 # Buildbot web UI
        9101 # Buildbot Prometheus metrics
        445 # SMB
        139 # NetBIOS
        8384 # Syncthing web UI
        22000 # Syncthing sync protocol
        8085 # RomM web UI
        8086 # RetroArch WebDAV (Cloud Sync)
        5000 # Zot OCI registry
      ];
      allowedUDPPorts = [
        111 # rpcbind/portmapper
        2049 # nfs
        20048 # mountd
        137 # NetBIOS name service
        138 # NetBIOS datagram
        22000 # Syncthing device discovery (broadcast)
      ];
    };
  };

  # Custom modules configuration
  modules = {
    adguard.enable = true;

    # Additional vault-agent secrets (base.nix provides tailscale_authkey + attic_push_token,
    # k3s.nix provides k3s_token)
    vault-agent.secrets = {
      attic_server_token_key = {
        path = "secret/nixos/attic";
        field = "server_token_key";
        owner = "atticd";
        group = "atticd";
      };
      buildbot_worker_password = {
        path = "secret/nixos/buildbot";
        field = "worker_password";
        owner = "buildbot";
      };
      buildbot_worker_password_plain = {
        path = "secret/nixos/buildbot";
        field = "worker_password_plain";
        owner = "buildbot-worker";
      };
      forgejo_token = {
        path = "secret/nixos/forgejo-buildbot";
        field = "token";
        owner = "buildbot";
      };
      forgejo_webhook_secret = {
        path = "secret/nixos/forgejo-buildbot";
        field = "webhook_secret";
        owner = "buildbot";
      };
      forgejo_oauth_secret = {
        path = "secret/nixos/forgejo-buildbot";
        field = "oauth_secret";
        owner = "buildbot";
      };
      forgejo_ssh_key = {
        path = "secret/nixos/forgejo-buildbot";
        field = "ssh_key";
        owner = "buildbot-worker";
      };
      cloudflared_tunnel_creds = {
        path = "secret/nixos/cloudflared";
        field = "tunnel_creds";
        owner = "cloudflared";
        group = "cloudflared";
      };
      immich_secrets = {
        path = "secret/nixos/immich";
        field = "secrets";
        owner = "immich";
        group = "immich";
      };
      # Offsite backups (issue #41): B2 credentials + restic repo password.
      # S3-style var names: restic talks to B2 via its S3-compatible endpoint
      # because keys created after B2's v3 API cutover can't authorize
      # restic's native b2 backend (b2_authorize_account 400).
      b2_env = {
        path = "secret/nixos/backblaze";
        template = ''
          AWS_ACCESS_KEY_ID={{ with secret "secret/data/nixos/backblaze" }}{{ .Data.data.key_id }}{{ end }}
          AWS_SECRET_ACCESS_KEY={{ with secret "secret/data/nixos/backblaze" }}{{ .Data.data.application_key }}{{ end }}
        '';
      };
      restic_pw = {
        path = "secret/nixos/restic";
        field = "password";
      };
    };

    k3s = {
      enable = true;
      podCidr = "10.42.3.0/24";
    };

    # Keepalived for HA DNS - theoden is primary
    keepalived = {
      enable = true;
      priority = 100;
    };

    # Skip reboot while Buildbot has a running builder. Metrics unreachable
    # counts as busy (conservative). Gauge lives on buildbot-prometheus :9101.
    comin.autoReboot = {
      enable = true;
      calendar = "*-*-* 04:45:00";
      preRebootCheck = ''
        set -eu
        metrics=$(curl -fsS --max-time 5 http://127.0.0.1:9101/metrics) || {
          echo "comin-auto-reboot: buildbot metrics unreachable; treating as busy"
          exit 1
        }
        running=$(printf '%s\n' "$metrics" | awk '/^buildbot_builders_running_total / { print $2; exit }')
        if [ -z "$running" ]; then
          echo "comin-auto-reboot: buildbot_builders_running_total missing; treating as busy"
          exit 1
        fi
        case "$running" in
          0|0.0) exit 0 ;;
          *)
            echo "comin-auto-reboot: buildbot builders running ($running); skipping"
            exit 1
            ;;
        esac
      '';
    };
  };

  # Pre-create service users so SOPS can set secret ownership during activation
  users = {
    users = {
      ammar.extraGroups = [ "storage" ];
      atticd = {
        isSystemUser = true;
        group = "atticd";
      };
      cloudflared = {
        isSystemUser = true;
        group = "cloudflared";
      };
      # One Buildbot build user. max-jobs=1, so no shared nixbld uid lock.
      nixbld-ci = {
        isSystemUser = true;
        group = "nixbld-ci";
        extraGroups = [ "nixbld-ci" ];
      };
    };
    groups = {
      atticd = { };
      cloudflared = { };
      nixbld-ci = { };
    };
  };

  # Theoden has extra node exporter collectors (textfile for Attic chunk checks)
  services.prometheus.exporters.node = {
    enabledCollectors = [ "textfile" ];
    extraFlags = [ "--collector.textfile.directory=/var/lib/attic-monitor" ];
  };

  zramSwap = {
    enable = true;
    memoryPercent = 50;
    algorithm = "zstd";
  };

  services = {
    # Prometheus postgres exporter for database metrics
    prometheus.exporters.postgres = {
      enable = true;
      port = 9187;
      openFirewall = true;
      runAsLocalSuperUser = true;
    };

    # Syncthing for game save sync (Desktop ↔ Deck ↔ Steam Machine ↔ theoden).
    syncthing = {
      enable = true;
      user = "ammar";
      group = "storage";
      dataDir = "/home/ammar/.syncthing";

      # Device IDs are cert-derived and therefore per-install, so keep the
      # declared peers enforced without deleting a device added by hand after a
      # reinstall. With the default (true) every undeclared peer is removed on
      # each activation, which is why pairing via the web UI never survived.
      overrideDevices = false;

      settings = {
        gui = {
          user = "ammar";
          password = ""; # No password on LAN, firewall-restricted
        };
        devices = syncthingPeers;
        folders."game-saves" = {
          path = "/mnt/storage/games/saves";
          id = "game-saves";
          devices = builtins.attrNames syncthingPeers;
        };
      };
    };

    # NFS Server
    # /srv/nfs is the NFSv4 pseudo-root (fsid=0). The four disk2 binds are
    # separate filesystems from the server's point of view, so each is
    # exported explicitly with `mountpoint` — the export only activates if the
    # bind is actually mounted, which fails closed instead of silently serving
    # the empty directory underneath. crossmnt is deliberately not used: it
    # would export whatever happens to be mounted below /srv/nfs.
    # Explicit fsid per export because all four binds live on the same ext4
    # (disk2); nfsd's UUID-derived fsid would collide across them.
    nfs.server = {
      enable = true;
      exports = ''
        /srv/nfs 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash,insecure,fsid=0,anonuid=1500,anongid=1500)
        /srv/nfs/zot 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash,insecure,mountpoint,fsid=1,anonuid=1500,anongid=1500)
        /srv/nfs/voicemails 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash,insecure,mountpoint,fsid=2,anonuid=1500,anongid=1500)
        /srv/nfs/persona-mcp 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash,insecure,mountpoint,fsid=3,anonuid=1500,anongid=1500)
        /srv/nfs/attic 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash,insecure,mountpoint,fsid=4,anonuid=1500,anongid=1500)
      '';
    };

    # Samba file server (for Steam Deck and other clients)
    samba = {
      enable = true;
      openFirewall = false; # Already opened above with other ports
      settings = {
        global = {
          workgroup = "WORKGROUP";
          "server string" = "theoden";
          "netbios name" = "theoden";
          security = "user";
          "map to guest" = "never";
          "hosts allow" = "192.168.1. 100.64. 127.0.0.1 localhost";
          "hosts deny" = "0.0.0.0/0";
          "guest account" = "nobody";
        };
        storage = {
          path = "/mnt/storage";
          browseable = "yes";
          "read only" = "no";
          "valid users" = "ammar";
          "force group" = "storage";
          "create mask" = "0664";
          "directory mask" = "2775";
        };
      };
    };

    # Samba Web Services Discovery (network browsing)
    samba-wsdd = {
      enable = true;
      openFirewall = true;
    };

    # Offsite backups to Backblaze B2 (issue #41). Credentials rendered by
    # vault-agent (b2_env + restic_pw). Separate repo path per dataset so
    # retention and restores are independent.
    restic.backups =
      let
        offsiteDefaults = {
          environmentFile = "/run/secrets/b2_env";
          passwordFile = "/run/secrets/restic_pw";
          initialize = true;
          pruneOpts = [
            "--keep-daily 7"
            "--keep-weekly 4"
            "--keep-monthly 6"
            "--keep-yearly 2"
          ];
        };
      in
      {
        postgres-offsite = offsiteDefaults // {
          repository = "s3:s3.us-east-005.backblazeb2.com/ammars-homelab-offsite/theoden/postgres";
          paths = [ "/var/backup/postgres" ];
          backupPrepareCommand = ''
            install -d -o postgres -g postgres -m 700 /var/backup/postgres
            ${pkgs.util-linux}/bin/runuser -u postgres -- ${config.services.postgresql.package}/bin/pg_dumpall -f /var/backup/postgres/all.sql
          '';
          timerConfig = {
            OnCalendar = "02:15";
            Persistent = true;
          };
        };
        immich-offsite = offsiteDefaults // {
          repository = "s3:s3.us-east-005.backblazeb2.com/ammars-homelab-offsite/theoden/immich";
          paths = [ "/srv/nfs/immich" ];
          timerConfig = {
            OnCalendar = "03:00";
            Persistent = true;
          };
        };
        game-saves-offsite = offsiteDefaults // {
          repository = "s3:s3.us-east-005.backblazeb2.com/ammars-homelab-offsite/theoden/game-saves";
          paths = [ "/mnt/storage/games/saves" ];
          timerConfig = {
            OnCalendar = "04:00";
            Persistent = true;
          };
        };
        romm-offsite = offsiteDefaults // {
          repository = "s3:s3.us-east-005.backblazeb2.com/ammars-homelab-offsite/theoden/romm";
          # assets = user-uploaded saves/states/screenshots; config = config.yml;
          # DB dump written by prepare command. resources/ (scraped artwork) and
          # the ROM library are re-derivable, so excluded.
          paths = [
            "/var/backup/romm"
            "/var/lib/romm/assets"
            "/var/lib/romm/config"
          ];
          # MYSQL_PWD comes from the container's own environment (romm-env),
          # so the password never appears in host argv.
          #
          # Dump to .tmp and only move it into place on success: the shell
          # truncates the redirect target before podman runs, so a dead romm-db
          # used to destroy the last good dump before failing.
          backupPrepareCommand = ''
            install -d -m 700 /var/backup/romm
            ${pkgs.podman}/bin/podman exec romm-db sh -c 'MYSQL_PWD=$MARIADB_PASSWORD exec mariadb-dump -u romm romm' > /var/backup/romm/romm.sql.tmp \
              && mv /var/backup/romm/romm.sql.tmp /var/backup/romm/romm.sql
          '';
          timerConfig = {
            OnCalendar = "04:30";
            Persistent = true;
          };
        };
        # Voicemails + persona-mcp: small, irreplaceable, and now served from a
        # single disk (no mergerfs redundancy of any kind). Backed up from the
        # disk2 source paths rather than /srv/nfs so the job doesn't depend on
        # the bind or the NFS server being up.
        nfs-small-offsite = offsiteDefaults // {
          repository = "s3:s3.us-east-005.backblazeb2.com/ammars-homelab-offsite/theoden/nfs-small";
          paths = [
            "/mnt/disk2/voicemails"
            "/mnt/disk2/persona-mcp"
          ];
          timerConfig = {
            OnCalendar = "03:30";
            Persistent = true;
          };
        };
        paperless-offsite = offsiteDefaults // {
          # Document media (the irreplacable part). Whoosh index and the
          # auto-generated secret_key in dataDir are re-derivable/regeneratable
          # and excluded. DB covered by postgres-offsite (pg_dumpall).
          repository = "s3:s3.us-east-005.backblazeb2.com/ammars-homelab-offsite/theoden/paperless";
          paths = [ "/srv/nfs/paperless/media" ];
          timerConfig = {
            OnCalendar = "05:00";
            Persistent = true;
          };
        };
      };

    # PostgreSQL for Attic and Buildbot
    postgresql = {
      enable = true;
      package = pkgs.postgresql_16;
      ensureDatabases = [
        "atticd"
        "buildbot"
        "immich"
      ];
      ensureUsers = [
        {
          name = "atticd";
          ensureDBOwnership = true;
        }
        {
          name = "buildbot";
          ensureDBOwnership = true;
        }
        {
          name = "immich";
          ensureDBOwnership = true;
        }
      ];
      authentication = lib.mkForce ''
        # TYPE  DATABASE        USER            ADDRESS                 METHOD
        local   all             all                                     peer
        host    all             all             127.0.0.1/32            scram-sha-256
        host    all             all             ::1/128                 scram-sha-256
      '';
    };

    # Attic binary cache
    atticd = {
      enable = true;
      environmentFile = "/run/secrets/attic_server_token_key";
      settings = {
        listen = "[::]:8080";
        # user= is pinned: newer attic (sqlx/whoami) can't resolve its username
        # under DynamicUser+PrivateUsers and falls back to "anonymous" -> peer auth fails
        database.url = "postgresql:///atticd?host=/run/postgresql&user=atticd";
        storage = {
          type = "local";
          path = "/srv/nfs/attic";
        };
        chunking = {
          nar-size-threshold = 65536;
          min-size = 16384;
          avg-size = 65536;
          max-size = 262144;
        };
        compression.type = "zstd";
        garbage-collection = {
          interval = "12 hours";
          default-retention-period = "1 month";
        };
      };
    };

    # Buildbot-nix CI/CD for the private LAN Forgejo (served via k8s Traefik, not the tunnel)
    buildbot-nix = {
      packages = {
        # Newer wrapPythonPrograms requires one list item per wrapper argument.
        buildbot-effects =
          (buildbotPackages.python.pkgs.callPackage (
            inputs.buildbot-nix + "/packages/buildbot-effects.nix"
          ) { }).overrideAttrs
            {
              makeWrapperArgs = [
                "--prefix"
                "PATH"
                ":"
                (lib.makeBinPath [ pkgs.bubblewrap ])
              ];
            };
        inherit (fixedBuildbotPackages)
          python
          buildbot
          buildbot-worker
          buildbot-plugins
          ;
      };
      master = {
        enable = true;
        domain = "ci.dimensiondoor.xyz";
        useHTTPS = true; # Behind Cloudflare Tunnel
        authBackend = "gitea";
        workersFile = "/run/secrets/buildbot_worker_password";
        buildSystems = [ "x86_64-linux" ];
        evalMaxMemorySize = 2048;
        # One worker: two concurrent heavy eval attrs crossed MemoryHigh and reclaim stalled them to timeout.
        evalWorkerCount = 1;
        buildMaxSilentTime = 3600;
        gitea = {
          enable = true;
          instanceUrl = "https://git.dimensiondoor.xyz";
          tokenFile = "/run/secrets/forgejo_token";
          webhookSecretFile = "/run/secrets/forgejo_webhook_secret";
          oauthId = "33ea8a24-6143-441f-af12-ac214a2048fe";
          oauthSecretFile = "/run/secrets/forgejo_oauth_secret";
          topic = "buildbot-nix";
        };
        admins = [ "ammar" ];
        # Disable GC root registration — buildbot builds are pushed to Attic
        # binary cache, so full closures don't need to be pinned on local disk.
        branches = {
          disable-gcroots = {
            matchGlob = "*";
            registerGCRoots = false;
          };
        };
      };
      worker = {
        enable = true;
        workerPasswordFile = "/run/secrets/buildbot_worker_password_plain";
        workers = 1;
        nixEvalJobs = {
          package = patchedNixEvalJobs;
        };
      };
    };

    # Buildbot Prometheus metrics exporter (port 9101, node_exporter uses 9100)
    # Override pythonPackages to inject buildbot-prometheus into buildbot-nix's
    # Python environment. buildbot-nix hardcodes this list so we must replicate
    # all original packages plus our addition.
    buildbot-master.pythonPackages = lib.mkForce (ps: [
      (ps.toPythonModule buildbotPackages.buildbot-worker)
      patchedBuildbotNix
      buildbotPackages.buildbot-effects
      buildbotPackages.buildbot-plugins.www
      buildbotPackages.buildbot-gitea
      buildbot-prometheus
    ]);
    buildbot-master.reporters = [ "reporters.Prometheus(port=9101)" ];

    # Cloudflare Tunnel for external access (webhooks)
    cloudflared = {
      enable = true;
      tunnels = {
        "b33ec739-7324-4c6f-b6fa-daedbe0828c8" = {
          credentialsFile = "/run/secrets/cloudflared_tunnel_creds";
          # Cloudflare's IPv4 tunnel edges time out on this host; IPv6 works.
          edgeIPVersion = "6";
          default = "http_status:404";
          ingress = {
            "voicemail.dimensiondoor.xyz" = {
              service = "https://192.168.1.52";
              originRequest.noTLSVerify = true; # Internal traffic, skip cert validation
            };
            "pyghtcast-mcp.dimensiondoor.xyz" = {
              service = "https://192.168.1.52";
              originRequest.noTLSVerify = true; # Internal traffic, skip cert validation
            };
          };
        };
      };
    };

    # Immich photo management
    # ML processing offloaded to rohan (GPU-accelerated via Podman)
    immich = {
      enable = true;
      port = 2283;
      host = "0.0.0.0";
      mediaLocation = "/srv/nfs/immich";
      database.createDB = false; # Using ensureDBOwnership above
      secretsFile = "/run/secrets/immich_secrets";
      settings = {
        machineLearning = {
          urls = [ "http://192.168.1.24:3003" ]; # rohan ML endpoint
        };
        oauth = {
          enabled = true;
          issuerUrl = "https://auth.dimensiondoor.xyz/application/o/immich/";
          clientId = "immich";
          clientSecret = "DB_SECRET:oauth_client_secret"; # From secretsFile
          scope = "openid email profile";
          buttonText = "Login with Authentik";
          autoRegister = true;
        };
        storageTemplate = {
          enabled = true;
          template = "{{y}}/{{MM}}/{{dd}}/{{filename}}";
        };
      };
    };
  };

  # Immich user needs storage group for NFS write access
  users.users.immich = {
    extraGroups = [ "storage" ];
  };

  # Attic chunk integrity check: detects DB records with missing chunk files on disk.
  # Runs daily and writes a Prometheus textfile metric picked up by node_exporter.
  systemd = {
    tmpfiles.rules = [
      "d /var/lib/attic-monitor 0755 atticd atticd -"
    ];

    slices.buildbot-ci = {
      description = "Shared cap for Buildbot worker, dedicated Nix daemon, and Attic watch-store";
      sliceConfig = {
        CPUQuota = "300%";
        MemoryHigh = "8G";
        MemoryMax = "10G";
        MemorySwapMax = "2G";
      };
    };

    # Services that consume vault-agent secrets must wait for rendering
    services = {
      # Refresh collation versions before ensureDatabases runs CREATE DATABASE.
      # A nixpkgs glibc bump leaves template1 recording the old collation
      # version; CREATE DATABASE (clones template1) then fails with
      # "collation version mismatch", breaking ensureDatabases and any unit
      # requiring postgresql.target. Idempotent — matching DBs emit a harmless
      # NOTICE. See docs/content/postmortems/2026-07-07-1300-postgres-collation-mismatch.md
      postgresql-setup.preStart = ''
        for i in $(seq 1 30); do
          psql -d postgres -tAc "SELECT 1" >/dev/null 2>&1 && break
          sleep 1
        done
        psql -d postgres -tAc "SELECT datname FROM pg_database WHERE datallowconn" \
          | while read -r db; do
              psql -d postgres -c "ALTER DATABASE \"$db\" REFRESH COLLATION VERSION;" >/dev/null 2>&1 || true
            done
      '';

      restic-backups-postgres-offsite.after = [
        "vault-agent-default.service"
        "postgresql.service"
      ];
      restic-backups-immich-offsite.after = [ "vault-agent-default.service" ];
      restic-backups-game-saves-offsite.after = [ "vault-agent-default.service" ];
      restic-backups-romm-offsite.after = [
        "vault-agent-default.service"
        "romm-db.service"
      ];
      restic-backups-paperless-offsite.after = [ "vault-agent-default.service" ];
      restic-backups-nfs-small-offsite = {
        after = [ "vault-agent-default.service" ];
        unitConfig.RequiresMountsFor = [ "/mnt/disk2" ];
      };

      # Fail the export rather than serve an empty directory if a disk2 bind
      # didn't come up (nixpkgs has no `requiresMountsFor` option here).
      nfs-server.unitConfig.RequiresMountsFor = [
        "/srv/nfs/zot"
        "/srv/nfs/voicemails"
        "/srv/nfs/persona-mcp"
        "/srv/nfs/attic"
      ];

      # Restic backup for game saves (S3-ready via S3_REPO env var)
      restic-backup-game-saves = {
        description = "Restic backup for game saves";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        path = [ pkgs.restic ];
        environment = {
          RESTIC_REPOSITORY = "/mnt/storage/games/.restic-saves";
          RESTIC_PASSWORD_FILE = "/dev/null"; # No encryption for LAN storage; swap for S3 key file when migrating
          # systemd units have no HOME, so restic's default ~/.cache lookup
          # fails and the job never ran. Point it at a managed cache dir.
          RESTIC_CACHE_DIR = "/var/cache/restic-game-saves";
        };
        serviceConfig = {
          Type = "oneshot";
          CacheDirectory = "restic-game-saves";
          ExecStart = pkgs.writeShellScript "restic-backup-game-saves" ''
            set -euo pipefail
            REPO="''${S3_REPO:-$RESTIC_REPOSITORY}"
            if [ "$REPO" != "$RESTIC_REPOSITORY" ]; then
              echo "Using S3 repo: $REPO"
            fi
            exec ${pkgs.restic}/bin/restic backup /mnt/storage/games/saves \
              --repo "$REPO" \
              --insecure-no-password \
              --verbose
          '';
        };
      };

      # Restic retention (prune old snapshots)
      restic-forget-game-saves = {
        description = "Restic forget/prune for game saves";
        after = [ "restic-backup-game-saves.service" ];
        path = [ pkgs.restic ];
        environment = {
          RESTIC_REPOSITORY = "/mnt/storage/games/.restic-saves";
          RESTIC_PASSWORD_FILE = "/dev/null";
          RESTIC_CACHE_DIR = "/var/cache/restic-game-saves";
        };
        serviceConfig = {
          Type = "oneshot";
          CacheDirectory = "restic-game-saves";
          ExecStart = pkgs.writeShellScript "restic-forget-game-saves" ''
            set -euo pipefail
            REPO="''${S3_REPO:-$RESTIC_REPOSITORY}"
            ${pkgs.restic}/bin/restic forget \
              --repo "$REPO" \
              --insecure-no-password \
              --keep-daily 30 \
              --prune \
              --verbose
          '';
        };
      };

      buildbot-nix-daemon = {
        description = "Nix daemon for Buildbot chroot store";
        wantedBy = [ "multi-user.target" ];
        after = [ "mnt-disk1.mount" ];
        requires = [ "mnt-disk1.mount" ];
        environment = {
          NIX_DAEMON_SOCKET_PATH = buildbotStoreSocket;
        };
        unitConfig = {
          RequiresMountsFor = [ buildbotStoreRoot ];
          ConditionPathIsMountPoint = "/mnt/disk1";
        };
        serviceConfig = {
          ExecStartPre = [
            "${pkgs.coreutils}/bin/install -d -m 0755 ${buildbotStoreRoot}"
            "${pkgs.coreutils}/bin/install -d -m 1775 -o root -g nixbld-ci ${buildbotStoreRoot}/nix/store"
            "${pkgs.coreutils}/bin/install -d -m 0700 -o root -g root ${buildbotBuildDir}"
          ];
          ExecStart = "${config.nix.package}/bin/nix daemon --store ${buildbotStoreRoot} --option build-users-group nixbld-ci --option max-jobs 1 --option cores 2 --option build-dir ${buildbotBuildDir}";
          KillMode = "process";
          LimitNOFILE = 1048576;
          TasksMax = 1048576;
          Restart = "on-failure";
          RestartSec = 5;
          CPUQuota = "300%";
          MemoryHigh = "6G";
          MemoryMax = "8G";
          MemorySwapMax = "2G";
          Slice = "buildbot-ci.slice";
        };
      };
      buildbot-master = {
        after = [ "vault-agent-default.service" ];
        wants = [ "vault-agent-default.service" ];
        serviceConfig = {
          Restart = "on-failure";
          RestartSec = 5;
        };
      };
      buildbot-worker = {
        after = [
          "vault-agent-default.service"
          "buildbot-nix-daemon.service"
        ];
        wants = [ "vault-agent-default.service" ];
        requires = [ "buildbot-nix-daemon.service" ];
        environment = {
          NIX_REMOTE = buildbotStoreUrl;
        };
        unitConfig.RequiresMountsFor = [ buildbotStoreRoot ];
        serviceConfig = {
          CPUQuota = "200%";
          MemoryHigh = "7G";
          MemoryMax = "8G";
          MemorySwapMax = "2G";
          Slice = "buildbot-ci.slice";
        };
      };
      attic-cache-config =
        let
          atticdCfg = config.services.atticd;
          payload = pkgs.writeText "attic-middle-earth-upstream-cache-keys.json" (
            builtins.toJSON {
              upstream_cache_key_names = config.services.attic-watch-store.upstreamCacheKeyNames;
            }
          );
        in
        {
          description = "Apply Attic middle-earth upstream cache key names";
          wantedBy = [ "multi-user.target" ];
          after = [
            "atticd.service"
            "vault-agent-default.service"
          ];
          requires = [ "atticd.service" ];
          wants = [ "vault-agent-default.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            EnvironmentFile = atticdCfg.environmentFile;
            DynamicUser = true;
            User = atticdCfg.user;
            Group = atticdCfg.group;
            UMask = "0077";
          };
          script = ''
            set -euo pipefail
            set +x
            token="$(${atticdCfg.package}/bin/atticadm -f "${atticdCfg.configFile}" make-token --sub attic-cache-config --validity 10m --configure-cache middle-earth)"
            ${pkgs.curl}/bin/curl \
              --fail --show-error \
              --connect-timeout 5 \
              --max-time 15 \
              --retry 5 \
              --retry-max-time 60 \
              --retry-connrefused \
              -X PATCH \
              --header 'Content-Type: application/json' \
              --data-binary "@${payload}" \
              --config - \
              http://localhost:8080/_api/v1/cache-config/middle-earth \
            <<EOF
            header = "Authorization: Bearer $token"
            EOF
          '';
        };

      attic-watch-store = {
        after = [ "buildbot-nix-daemon.service" ];
        requires = [ "buildbot-nix-daemon.service" ];
        path = lib.mkForce [
          pkgs.coreutils
          patchedAtticClient
        ];
        environment = {
          NIX_REMOTE = buildbotStoreUrl;
          ATTIC_WATCH_STORE_PATH = "${buildbotStoreRoot}/nix/store";
        };
        serviceConfig = {
          Slice = "buildbot-ci.slice";
        };
      };
      atticd = {
        after = [ "vault-agent-default.service" ];
        wants = [ "vault-agent-default.service" ];
        partOf = [ "srv-nfs-attic.mount" ];
        unitConfig.RequiresMountsFor = [ "/srv/nfs/attic" ];
      };
      cloudflared-tunnel-b33ec739-7324-4c6f-b6fa-daedbe0828c8 = {
        after = [ "vault-agent-default.service" ];
        wants = [ "vault-agent-default.service" ];
      };
      immich-server = {
        after = [ "vault-agent-default.service" ];
        wants = [ "vault-agent-default.service" ];
      };

      attic-chunk-check = {
        description = "Check Attic binary cache chunk integrity";
        after = [
          "atticd.service"
          "postgresql.service"
        ];
        path = [
          config.services.postgresql.package
          pkgs.findutils
        ];
        unitConfig.RequiresMountsFor = [ "/srv/nfs/attic" ];
        serviceConfig = {
          Type = "oneshot";
          User = "atticd";
        };
        script =
          let
            checkScript = pkgs.writeShellScript "attic-chunk-check" ''
              set -euo pipefail
              STORAGE_PATH="/srv/nfs/attic"
              OUTFILE="/var/lib/attic-monitor/attic.prom"
              DB_LIST=$(mktemp)
              FS_LIST=$(mktemp)
              trap 'rm -f "$DB_LIST" "$FS_LIST"' EXIT

              # All valid chunk filenames expected by DB (strip "local:" prefix, sort)
              psql -U atticd -d atticd -t -A \
                -c "SELECT remote_file_id FROM chunk WHERE state = 'V'" \
                | sed 's/^local://' | sort > "$DB_LIST"

              # All chunk files actually present on disk (just filename, sort)
              find "$STORAGE_PATH" -name '*.chunk' -printf '%f\n' | sort > "$FS_LIST"

              # Chunks in DB but missing on disk
              orphaned=$(comm -23 "$DB_LIST" "$FS_LIST" | wc -l)
              total=$(wc -l < "$DB_LIST")

              cat > "$OUTFILE" <<EOF
              # HELP attic_orphaned_chunks Chunk DB records with no corresponding file on disk
              # TYPE attic_orphaned_chunks gauge
              attic_orphaned_chunks $orphaned
              # HELP attic_chunks_total Total valid chunk records in Attic database
              # TYPE attic_chunks_total gauge
              attic_chunks_total $total
              EOF
            '';
          in
          "${checkScript}";
      };

      # Buildbot creates direct root links on the client filesystem even when
      # NIX_REMOTE points at the dedicated daemon. GC must run only while the
      # worker is stopped: nix-eval-jobs cannot root queued derivations through
      # a daemon store, so concurrent GC could remove them before child builds.
      buildbot-gcroots-cleanup = {
        description = "Remove Buildbot GC roots while its worker is stopped";
        after = [ "buildbot-nix-daemon.service" ];
        requires = [ "buildbot-nix-daemon.service" ];
        path = [
          pkgs.coreutils
          pkgs.findutils
          config.nix.package
        ];
        environment = {
          NIX_REMOTE = buildbotStoreUrl;
        };
        unitConfig.RequiresMountsFor = [ buildbotStoreRoot ];
        serviceConfig = {
          Type = "oneshot";
          ExecCondition = pkgs.writeShellScript "buildbot-gc-worker-stopped" ''
            if ${pkgs.systemd}/bin/systemctl is-active --quiet buildbot-worker.service; then
              echo "Buildbot worker is active; stop it before garbage collection" >&2
              exit 1
            fi
          '';
        };
        script = ''
          set -euo pipefail
          GCROOTS_DIR=/nix/var/nix/gcroots/per-user/buildbot-worker
          if [ -d "$GCROOTS_DIR" ]; then
            echo "Removing Buildbot GC roots under $GCROOTS_DIR"
            find "$GCROOTS_DIR" -type l -delete
          else
            echo "No Buildbot GC roots directory found at $GCROOTS_DIR"
          fi
          echo "Running nix-store --gc"
          nix-store --gc
        '';
      };
    };

    timers = {
      restic-backup-game-saves = {
        description = "Run Restic backup for game saves daily";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "daily";
          RandomizedDelaySec = "1h";
          Persistent = true;
        };
      };

      # forget/prune was only ever ordered after the backup unit — with no
      # timer it never ran, so snapshots were never pruned.
      restic-forget-game-saves = {
        description = "Run Restic forget/prune for game saves weekly";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "Sun *-*-* 03:00:00";
          Persistent = true;
        };
      };

      attic-chunk-check = {
        description = "Run Attic chunk integrity check daily";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "daily";
          OnBootSec = "15min";
          RandomizedDelaySec = "1h";
        };
      };

    };
  };
}
