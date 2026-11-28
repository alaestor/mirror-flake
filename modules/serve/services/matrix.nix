/**
  Local Tuwunel Matrix service without public ingress policy.
*/
{ self, ... }:
{
  flake.modules.nixos.serve-matrix =
    { config, lib, ... }:
    let
      cfg = config.serve.matrix;
    in
    {
      imports = [ self.modules.nixos.service-hardening ];

      options.serve.matrix = {
        enable = lib.mkEnableOption "the local Tuwunel Matrix service";

        serverName = lib.mkOption {
          type = lib.types.nonEmptyStr;
          description = "Matrix server name.";
        };

        address = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Local Tuwunel listener address.";
        };

        port = lib.mkOption {
          type = lib.types.port;
          default = 6167;
          description = "Local Tuwunel listener port.";
        };

        maxRequestSize = lib.mkOption {
          type = lib.types.ints.positive;
          default = self.lib.units.IEC.bytes.GiB 2;
          description = "Maximum Matrix request size in bytes.";
        };
      };

      config = lib.mkIf cfg.enable {
        serviceHardening.units.tuwunel = { };
        security.apparmor = {
          enable = true;
          policies.serve-tuwunel.profile = ''
            profile serve-tuwunel flags=(attach_disconnected) {
              ${lib.getExe config.services.matrix-tuwunel.package} rix,
              ${builtins.storeDir}/** r,
              ${builtins.storeDir}/**/lib/** mr,
              ${builtins.storeDir}/**/lib64/** mr,
              owner /var/lib/${config.services.matrix-tuwunel.stateDirectory}/** rwk,
              owner /var/lib/${config.services.matrix-tuwunel.stateDirectory}/ rw,
              owner /var/lib/private/${config.services.matrix-tuwunel.stateDirectory}/** rwk,
              owner /var/lib/private/${config.services.matrix-tuwunel.stateDirectory}/ rw,
              owner /run/tuwunel/** rwk,
              /run/systemd/notify w,
              /etc/hosts r,
              /etc/resolv.conf r,
              /etc/nsswitch.conf r,
              /etc/ssl/** r,
              /etc/localtime r,
              /etc/machine-id r,
              /proc/** r,
              owner /proc/*/task/*/comm w,
              /sys/** r,
              owner /tmp/** rwk,
              /dev/null rw,
              /dev/urandom r,
              network inet,
              network inet6,
              network unix,
              signal (receive) peer=unconfined,
              signal (send, receive) peer=serve-tuwunel,
            }
          '';
        };
        systemd.services.tuwunel = {
          requires = [ "apparmor.service" ];
          after = [ "apparmor.service" ];
          unitConfig.AssertSecurity = "apparmor";
          serviceConfig = {
            AppArmorProfile = "serve-tuwunel";
            CapabilityBoundingSet = lib.mkDefault "";
          };
        };

        services.matrix-tuwunel = {
          enable = true;
          settings.global = {
            server_name = cfg.serverName;
            address = [ cfg.address ];
            port = [ cfg.port ];
            allow_registration = false;
            allow_federation = true;
            allow_encryption = true;
            federate_admin_room = false;
            delete_rooms_after_leave = true;
            max_request_size = cfg.maxRequestSize;
          };
        };
      };
    };
}
