/**
  Shared Caddy instance built with the Cerberus challenge plugin.

  The filesystem is read-only outside Caddy's state, logs, private runtime
  directory, and temporary storage. Hosts own additional storage boundaries.
  NixOS reloads use a private administrative Unix socket, not a TCP listener.
  HTTPS virtual hosts default to X25519MLKEM768, X25519, and P-384 key
  exchange, excluding P-256, with P-384 ACME certificate keys.
*/
{ self, ... }:
{
  flake.modules.nixos.serve-caddy =
    { config, lib, pkgs, ... }:
    let
      cfg = config.serve.caddy;
      adminSocket = "/run/caddy/admin.sock";
      ports = self.fleet.ports.shared;
    in
    {
      imports = [ self.modules.nixos.service-hardening ];

      options.serve.caddy = {
        enable = lib.mkEnableOption "the shared Caddy reverse proxy";

        bindAddress = lib.mkOption {
          type = lib.types.str;
          default = "0.0.0.0";
          description = "Address used by Caddy's default_bind global option.";
        };

        contact = lib.mkOption {
          type = lib.types.str;
          # INTENTIONAL: literal placeholder, not a real address. This text is
          # generic on purpose so it stays true regardless of which domain
          # (0x04.cc, bokunopi.co, ...) a given visitor landed on; per-domain
          # composition modules could override it with a real address per
          # domain if that's ever wanted, but nothing does today.
          default = "admin @ this domain";
          description = "Contact text displayed by the Cerberus challenge page.";
        };
        readOnlyRoots = lib.mkOption {
          type = lib.types.listOf (lib.types.addCheck lib.types.str (root: lib.hasPrefix "/" root && root != "/"));
          default = [ ];
          description = "Host-selected content roots readable by Caddy's AppArmor profile.";
        };
        tlsCurves = lib.mkOption {
          type = lib.types.listOf (lib.types.enum [
            "x25519mlkem768"
            "x25519"
            "secp256r1"
            "secp384r1"
            "secp521r1"
          ]);
          default = [
            "x25519mlkem768"
            "x25519"
            "secp384r1"
          ];
          description = "Ordered TLS key-exchange curves applied to HTTPS Caddy virtual hosts.";
        };
      };

      options.services.caddy.virtualHosts = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule ({ config, ... }:
          let
            addresses =
              (map lib.trim (lib.splitString "," config.hostName))
              ++ config.serverAliases;
            isPlainHttpAddress = addr:
              lib.hasPrefix "http://" addr
              || lib.hasPrefix ":" addr
              || lib.hasSuffix ":${toString ports.caddy-http}" addr;
            isPlainHttp = addresses != [ ] && lib.all isPlainHttpAddress addresses;
          in
          {
            config = lib.mkIf (cfg.enable && cfg.tlsCurves != [ ] && !isPlainHttp) {
              extraConfig = lib.mkBefore ''
                tls {
                  curves ${lib.concatStringsSep " " cfg.tlsCurves}
                }
              '';
            };
          }
        ));
      };

      config = lib.mkIf cfg.enable {
        serviceHardening.units.caddy.allowedCapabilities = [ "CAP_NET_BIND_SERVICE" ];

        security.apparmor = {
          enable = true;
          policies.serve-caddy.profile = ''
            # systemd's bind-mounted notify socket is disconnected in the
            # service mount namespace; attach it for a narrow path grant.
            profile serve-caddy flags=(attach_disconnected) {
              ${lib.getExe config.services.caddy.package} rix,
              ${builtins.storeDir}/** r,
              ${builtins.storeDir}/**/lib/** mr,
              ${builtins.storeDir}/**/lib64/** mr,
              /etc/caddy/** r,
              /etc/hosts r,
              /etc/resolv.conf r,
              /etc/nsswitch.conf r,
              /etc/ssl/** r,
              /etc/localtime r,
              /etc/machine-id r,
              /etc/pki/tls/certs/** r,
              /run/systemd/notify w,
              /run/nscd/socket rw,
              /proc/** r,
              /sys/** r,
              owner ${config.services.caddy.dataDir}/** rwk,
              owner ${config.services.caddy.dataDir}/ rw,
              owner ${config.services.caddy.logDir}/** rwk,
              owner ${config.services.caddy.logDir}/ rw,
              owner /run/caddy/** rwk,
              owner /run/caddy/ rw,
              owner /tmp/** rwk,
              owner /var/tmp/** rwk,
              ${lib.concatMapStringsSep "\n" (root: ''
                ${root}/ r,
                ${root}/** r,
              '') cfg.readOnlyRoots}
              /dev/null rw,
              /dev/urandom r,
              network inet,
              network inet6,
              network unix,
              capability net_bind_service,
              signal (receive) peer=unconfined,
              signal (send, receive) peer=serve-caddy,
            }
          '';
        };

        services.caddy = {
          enable = true;
          package = pkgs.caddy.withPlugins {
            plugins = [ "github.com/sjtug/cerberus@v0.4.6" ];
            hash = (self.data.readJSON "serve/caddy/source.json").hash;
          };
          dataDir = "/var/lib/caddy";
          # The nixpkgs module emits its own global `log` block from this
          # option; declaring another one in globalConfig is a parse error.
          logFormat = ''
            output stdout
            format json
          '';
          globalConfig = ''
            admin unix/${adminSocket}|0600
            default_bind ${cfg.bindAddress}
            http_port ${toString ports.caddy-http}
            https_port ${toString ports.caddy-https}
            cerberus {
              difficulty 12
              max_pending 512
              access_per_approval 200
              block_ttl "1h"
              pending_ttl "10m"
              approval_ttl "168h"
              max_mem_usage "512MiB"
              cookie_name "cerberus-auth"
              header_name "X-Cerberus-Status"
              title "Cerberus Challenge"
              mail "${cfg.contact}"
            }
            key_type p384
          '';
        };

        systemd.services.caddy = {
          requires = [ "apparmor.service" ];
          after = [ "apparmor.service" ];
          unitConfig.AssertSecurity = "apparmor";
          serviceConfig = {
            AppArmorProfile = "serve-caddy";
            ProtectSystem = lib.mkDefault "strict";
            # nixpkgs already grants dataDir; retain configured file-log support.
            ReadWritePaths = [ config.services.caddy.logDir "/run/caddy" ];
            ReadOnlyPaths = [ "/run" ];
            # Only the service account and root can reach the reload API.
            RuntimeDirectory = [ "caddy" ];
            RuntimeDirectoryMode = "0700";
            StateDirectoryMode = "0700";
            LogsDirectoryMode = "0700";
            UMask = "0077";
            PrivateTmp = lib.mkDefault true;
            # Reset the packaged unit's ambient set, which includes NET_ADMIN.
            AmbientCapabilities = [ "" "CAP_NET_BIND_SERVICE" ];
            CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
            ProtectKernelTunables = lib.mkDefault true;
            ProtectKernelModules = lib.mkDefault true;
            ProtectKernelLogs = lib.mkDefault true;
            ProtectControlGroups = lib.mkDefault true;
            ProtectClock = lib.mkDefault true;
            ProtectHostname = lib.mkDefault true;
            ProtectProc = lib.mkDefault "invisible";
            RestrictNamespaces = lib.mkDefault true;
            RestrictSUIDSGID = lib.mkDefault true;
            RestrictRealtime = lib.mkDefault true;
            LockPersonality = lib.mkDefault true;
            MemoryDenyWriteExecute = lib.mkDefault true;
            SystemCallArchitectures = lib.mkDefault "native";
            SystemCallFilter = [ "@system-service" ];
            RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
          };
        };
      };
    };
}
