# RomM - self-hosted ROM manager (https://romm.app)
#
# Runs 3 Podman Quadlet containers: romm (web), mariadb (required since 3.0),
# redis (cache for background tasks).
#
# Library bind-mounted read-only from /mnt/storage/games/library.
# State in /var/lib/romm{,-db,-redis} (local disk, not the storage pool).
# Secrets rendered to /run/secrets/romm-env by vault-agent (Consul Template
# re-applies ownership on every lease renewal — not ExecStartPost).
#
# Exposed on :8085, fronted by k8s traefik at https://romm.lan (IngressRoute +
# manual Endpoints to 192.168.1.27, cert from the lan-ca ClusterIssuer).
#
# Logs: journalctl -u romm.service / romm-db.service / romm-redis.service
{ config, pkgs, ... }:
let
  # env-file rendered by vault-agent from OpenBao secret/nixos/romm.
  # DB_PASSWD and MARIADB_PASSWORD share the db_passwd value so RomM and
  # mariadb agree on the user password.
  rommEnv = ''
    {{ with secret "secret/data/nixos/romm" }}
    DB_PASSWD={{ index .Data.data "db_passwd" }}
    MARIADB_PASSWORD={{ index .Data.data "db_passwd" }}
    ROMM_AUTH_SECRET_KEY={{ index .Data.data "auth_secret_key" }}
    SCREENSCRAPER_USER={{ index .Data.data "screenscraper_user" }}
    SCREENSCRAPER_PASSWORD={{ index .Data.data "screenscraper_password" }}
    STEAMGRIDDB_API_KEY={{ index .Data.data "steamgriddb_api_key" }}
    RETROACHIEVEMENTS_API_KEY={{ index .Data.data "retroachievements_api_key" }}
    IGDB_CLIENT_ID={{ index .Data.data "igdb_client_id" }}
    IGDB_CLIENT_SECRET={{ index .Data.data "igdb_client_secret" }}
    {{ end }}
  '';
in
{
  modules.vault-agent.secrets.romm-env = {
    path = "secret/nixos/romm";
    field = "db_passwd"; # ignored — template is set
    template = rommEnv;
    owner = "root";
    group = "root";
    mode = "0400";
  };

  systemd.tmpfiles.rules = [
    # MariaDB runs as UID 999. Root ownership blocks tc.log removal on shutdown.
    "d /var/lib/romm-db 0755 999 999 -"
    # redis runs as UID 999 inside the container (not root); the data dir
    # must be owned 999 so bgsave can fork+write temp-*.rdb. root:root 0755
    # causes 'Permission denied' on bgsave -> MISCONF -> login 500s.
    "d /var/lib/romm-redis 0755 999 999 -"
    "d /var/lib/romm 0755 root root -"
    "d /var/lib/romm/resources 0755 root root -"
    "d /var/lib/romm/assets 0755 root root -"
    "d /var/lib/romm/config 0755 root root -"
  ];

  virtualisation = {
    podman.enable = true;

    quadlet =
      let
        rommNet = config.virtualisation.quadlet.networks.romm.ref;
      in
      {
        # AdGuard binds 0.0.0.0:53 on theoden, which blocks podman's
        # aardvark-dns (wants <bridge-gateway>:53 for container name
        # resolution). Disabling podman DNS + pinning static IPs lets the
        # containers talk by IP without the :53 fight. External DNS still
        # works: containers inherit the host resolv.conf (192.168.1.53).
        # Proper fix for podman-on-theoden generically: bind AdGuard to
        # specific IPs instead of 0.0.0.0 — skipped, AdGuard is load-bearing.
        networks.romm.networkConfig = {
          subnets = [ "10.100.1.0/24" ];
          disableDns = true;
        };

        containers = {
          romm-db = {
            containerConfig = {
              image = "docker.io/library/mariadb:11";
              name = "romm-db";
              networks = [ rommNet ];
              ip = "10.100.1.10";
              environmentFiles = [ "/run/secrets/romm-env" ];
              environments = {
                MARIADB_RANDOM_ROOT_PASSWORD = "yes";
                MARIADB_DATABASE = "romm";
                MARIADB_USER = "romm";
              };
              volumes = [ "/var/lib/romm-db:/var/lib/mysql" ];
            };
            # /run/secrets/romm-env is wiped by sops-nix on every deploy and
            # re-rendered by vault-agent; order after it so the file exists.
            unitConfig = {
              After = [ "vault-agent-default.service" ];
              Wants = [ "vault-agent-default.service" ];
            };
            # An unclean reboot left InnoDB needing crash recovery; mariadb
            # died on start, and the default 100ms restart spacing burned the
            # 5-starts/10s limit instantly, latching the unit failed before
            # recovery could be looked at. 30s spacing keeps the start limit
            # meaningful (it still gives up) without the fast-fail flood.
            serviceConfig.RestartSec = 30;
          };

          romm-redis = {
            containerConfig = {
              image = "docker.io/library/redis:7";
              name = "romm-redis";
              networks = [ rommNet ];
              ip = "10.100.1.11";
              volumes = [ "/var/lib/romm-redis:/data" ];
              exec = "redis-server --appendonly yes";
            };
          };

          romm = {
            containerConfig = {
              # Pinned: majors run one-way database migrations. Back up before a bump.
              image = "docker.io/rommapp/romm:5.5.2";
              name = "romm";
              networks = [ rommNet ];
              ip = "10.100.1.12";
              publishPorts = [ "8085:8080" ];
              environmentFiles = [ "/run/secrets/romm-env" ];
              environments = {
                # IPs, not names — podman DNS is disabled on this net.
                DB_HOST = "10.100.1.10";
                DB_NAME = "romm";
                DB_USER = "romm";
                REDIS_HOST = "10.100.1.11";
                HASHEOUS_API_ENABLED = "true";
                HLTB_API_ENABLED = "true"; # HowLongToBeat — no key needed, free
              };
              volumes = [
                # Writable: web uploads create platform folders and ROM files here.
                "/mnt/storage/games/library:/romm/library"
                "/var/lib/romm/resources:/romm/resources"
                "/var/lib/romm/assets:/romm/assets"
                "/var/lib/romm/config:/romm/config"
              ];
            };
            # /run/secrets/romm-env is wiped by sops-nix on every deploy and
            # re-rendered by vault-agent; order after it so the file exists.
            #
            # PartOf mnt-storage.mount: a NixOS deploy that changes storage.nix
            # restarts mnt-storage.mount, creating a new mergerfs FUSE instance
            # while the old one lingers (busy bind-mounts block clean umount).
            # Without PartOf, romm keeps running bound to the DEAD old instance
            # -> ENOTCONN on /romm/library -> gunicorn boot fail -> nginx 502
            # (2026-07-07 incident). PartOf propagates the mount restart to romm
            # so podman recreates the container and re-binds the fresh instance;
            # After orders romm's start behind the mount coming up.
            unitConfig = {
              After = [
                "vault-agent-default.service"
                "mnt-storage.mount"
                "romm-db.service"
              ];
              Wants = [
                "vault-agent-default.service"
                "romm-db.service"
              ];
              PartOf = [ "mnt-storage.mount" ];
            };
            # Probe: verify the /romm/library bind is live right after start. A
            # stale dead-FUSE bind returns ENOTCONN -> gunicorn boot-loops while
            # nginx stays up, so systemd sees the unit "active" and stops
            # trying (2026-07-07 incident). Type=notify guarantees the container
            # is ready before ExecStartPost runs, so a plain podman exec is safe
            # (no retry loop). On a stale bind, stat exits 1 -> unit fails ->
            # Restart=always retries. Complements PartOf (which triggers the
            # restart on mount cycle); this confirms the restart landed clean.
            serviceConfig = {
              ExecStartPost = "${pkgs.podman}/bin/podman exec romm stat /romm/library";
              # Same crash-loop lesson as romm-db: slow the retries down so a
              # DB outage costs the journal seconds, not milliseconds.
              RestartSec = 30;
            };
          };
        };
      };
  };
}
