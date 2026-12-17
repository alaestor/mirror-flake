/**
  Bitmagnet DHT indexer and torrent search engine confined to a WireGuard VPN
  namespace, sharing the namespace with qBittorrent when present. Bitmagnet
  crawls the DHT (it does not scrape tracker websites) and serves a web UI and
  GraphQL API. Its Postgres index runs on the host and is reached through a
  Unix socket using peer authentication.

  This is a private host service, not a public domain composition. Ingress
  policy (which networks may reach the mapped ports) stays with the namespace
  owner or the host.
 */
{ inputs, self, ... }:
{
  flake.modules.nixos.serve-bitmagnet =
    { config, lib, ... }:
    let
      cfg = config.serve.bitmagnet;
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
            # The server socket belongs to PostgreSQL's mount namespace.
            profile serve-bitmagnet flags=(attach_disconnected) {
              ${lib.getExe config.services.bitmagnet.package} rix,
              ${builtins.storeDir}/** r,
              # Qt-free Go binary, but shared libraries must still map executable.
              ${builtins.storeDir}/**/lib/** mr,
              ${builtins.storeDir}/**/lib64/** mr,
              # nixpkgs writes the resolved config here, owned by the service user.
              /etc/xdg/bitmagnet/** r,
              /etc/passwd r,
              /run/postgresql/.s.PGSQL.${toString postgresPort} rw,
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

        assertions = [
          {
            assertion = ns.enable;
            message = "serve.bitmagnet requires vpnNamespaces.${cfg.namespace}.enable";
          }
        ];

        vpnNamespaces.${cfg.namespace} = {
          enable = lib.mkDefault true;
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
              host = "/run/postgresql";
              port = postgresPort;
              name = "bitmagnet";
              user = config.services.bitmagnet.user;
            };
          };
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
