/**
  Bitmagnet DHT indexer and torrent search engine confined to a WireGuard VPN
  namespace, sharing the namespace with qBittorrent when present. Bitmagnet
  crawls the DHT (it does not scrape tracker websites) and serves a web UI and
  GraphQL API. Its Postgres index runs on the host and is reached over the
  namespace's private veth, exempt from the tunnel kill switch.

  This is a private host service, not a public domain composition. Ingress
  policy (which networks may reach the mapped ports) stays with the namespace
  owner or the host. Bitmagnet opens the PostgreSQL port on its private
  host-side bridge for the database connection.
 */
{ inputs, self, ... }:
{
  flake.modules.nixos.serve-bitmagnet =
    { config, lib, ... }:
    let
      cfg = config.serve.bitmagnet;
      # The namespace Bitmagnet shares. Singular fields below use mkDefault so
      # an existing owner (serve-torrenting) wins; reading its addresses here is
      # safe because Bitmagnet declares the namespace itself when enabled.
      ns = config.vpnNamespaces.${cfg.namespace};
      postgresPort = config.services.postgresql.settings.port;
    in
    {
      imports = [
        inputs.vpn-confinement.nixosModules.default
        self.modules.nixos.service-hardening
      ];

      options.serve.bitmagnet = {
        enable = lib.mkEnableOption "the Bitmagnet DHT indexer in a confined WireGuard namespace";

        namespace = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "wgp2p";
          description = "VPN namespace used by Bitmagnet; shared with qBittorrent when present.";
        };

        wireguardConfigFile = lib.mkOption {
          type = lib.types.str;
          default = "/etc/custom-secrets/P2PUSCA560.conf";
          description = ''
            Runtime path to the WireGuard configuration. Only consulted when
            Bitmagnet creates the namespace; a namespace owner such as
            serve-torrenting takes precedence.
          '';
        };

        webuiPort = lib.mkOption {
          type = lib.types.port;
          default = 3333;
          description = "Bitmagnet web UI and GraphQL API port, mapped back to the host.";
        };

        dhtPort = lib.mkOption {
          type = lib.types.port;
          default = 3334;
          description = "Bitmagnet Kademlia DHT server port, inbound on the VPN interface.";
        };
      };

      config = lib.mkIf cfg.enable {
        serviceHardening.units.bitmagnet = { };

        security.apparmor = {
          enable = true;
          policies.serve-bitmagnet.profile = ''
            profile serve-bitmagnet {
              ${lib.getExe config.services.bitmagnet.package} rix,
              ${builtins.storeDir}/** r,
              # Qt-free Go binary, but shared libraries must still map executable.
              ${builtins.storeDir}/**/lib/** mr,
              ${builtins.storeDir}/**/lib64/** mr,
              # nixpkgs writes the resolved config here, owned by the service user.
              /etc/xdg/bitmagnet/** r,
              owner /var/lib/bitmagnet/** rwk,
              owner /var/lib/bitmagnet/ rw,
              owner /tmp/** rwk,
              owner /var/tmp/** rwk,
              /etc/hosts r,
              /etc/resolv.conf r,
              /etc/nsswitch.conf r,
              /etc/localtime r,
              /etc/ssl/** r,
              /proc/** r,
              /sys/** r,
              /dev/null rw,
              /dev/tty rw,
              /dev/urandom r,
              network inet,
              network inet6,
              network unix,
              signal (receive) peer=unconfined,
              signal (send, receive) peer=serve-bitmagnet,
            }
          '';
        };

        # Share the namespace with qBittorrent when present. mkDefault singular
        # fields defer to an existing owner; egress, the web port mapping, and
        # the DHT ports are additive. Ingress is intentionally not set here.
        vpnNamespaces.${cfg.namespace} = {
          enable = lib.mkDefault true;
          wireguardConfigFile = lib.mkDefault cfg.wireguardConfigFile;
          # Postgres on the host, reached over the veth instead of the tunnel.
          allowedEgress = [ ns.bridgeAddress ];
          portMappings = [
            {
              from = cfg.webuiPort;
              to = cfg.webuiPort;
            }
          ];
          # DHT is UDP-first; TCP is opened too because the daemon binds one port.
          vpn.allowedTCPPorts = [ cfg.dhtPort ];
          vpn.allowedUDPPorts = [ cfg.dhtPort ];
        };

        services.bitmagnet = {
          enable = true;
          useLocalPostgresDB = true;
          openFirewall = false;
          settings = {
            # nixpkgs declares http_server.port, but Bitmagnet reads
            # http_server.local_address; set the key Bitmagnet actually uses.
            http_server.local_address = ":${toString cfg.webuiPort}";
            dht_server.port = cfg.dhtPort;
            tmdb.enabled = false;
            postgres = {
              host = toString ns.bridgeAddress;
              port = postgresPort;
              name = "bitmagnet";
              user = "bitmagnet";
            };
          };
        };

        # VPN-Confinement names the host-side bridge after the namespace.
        networking.firewall.interfaces."${cfg.namespace}-br".allowedTCPPorts = [ postgresPort ];

        # Postgres listens on loopback and the namespace bridge. The trust rule
        # admits only the Bitmagnet database and role from the namespace IP.
        #
        # Upgrade gotcha: postgresql-setup creates the bitmagnet database from
        # template1. After a glibc collation upgrade, PostgreSQL refuses
        # CREATE DATABASE while template1's recorded collation version lags the
        # OS (and warns on postgres), so this service fails on its postgres
        # dependency. Remedy once as superuser: run
        # ALTER DATABASE <db> REFRESH COLLATION VERSION for the affected
        # databases (template1, postgres, and bitmagnet once it exists).
        services.postgresql = {
          settings.listen_addresses = lib.mkForce "localhost,${toString ns.bridgeAddress}";
          authentication = lib.mkAfter ''
            host bitmagnet bitmagnet ${toString ns.namespaceAddress}/32 trust
          '';
        };

        # The namespace oneshot assigns the bridge IP. PostgreSQL binds only
        # at startup and otherwise silently keeps just its loopback listener.
        # Do not depend on the tunnel: the database path is local to the host.
        systemd.services.postgresql = {
          wants = [ "${cfg.namespace}.service" ];
          after = [ "${cfg.namespace}.service" ];
        };

        systemd.services.bitmagnet = {
          requires = [ "apparmor.service" ];
          # Order after the tunnel so shutdown stops Bitmagnet before WireGuard
          # peers are removed; the namespace service binds it via vpnConfinement.
          after = [
            "apparmor.service"
            "${cfg.namespace}-tunnel.service"
          ];
          unitConfig.AssertSecurity = "apparmor";
          serviceConfig = {
            AppArmorProfile = "serve-bitmagnet";
            # nixpkgs sets DynamicUser alongside a named User and an /etc config
            # owned by that user. DynamicUser would run Bitmagnet as an unnamed
            # id that cannot read the config, so pin the named service account.
            DynamicUser = lib.mkForce false;
            NoNewPrivileges = true;
            CapabilityBoundingSet = "";
            ReadWritePaths = [ "/var/lib/bitmagnet" ];
          };
          vpnConfinement = {
            enable = true;
            vpnNamespace = cfg.namespace;
          };
        };
      };
    };
}
