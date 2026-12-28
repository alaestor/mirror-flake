/**
  Manage loopback SSH forwards with `tun <profile> start|stop|status`.
  Each profile owns one background SSH master. `tun status` checks all
  local control sockets, not the health of the remote services.
*/
{ self, ... }:
{
  flake.modules.homeManager.tun =
    { config, lib, pkgs, ... }:
    let
      inherit (lib) mkOption types;
      profiles = config.programs.tun.profiles;
      names = builtins.attrNames profiles;
      profile = types.submodule {
        options = {
          target = mkOption {
            type = types.strMatching "[^[:space:]-][^[:space:]]*";
            description = "SSH destination, including the remote user if needed.";
          };
          sshPort = mkOption {
            type = types.port;
            description = "SSH port on the remote host.";
          };
          port = mkOption {
            type = types.port;
            description = "TCP port on both local and remote loopback.";
          };
        };
      };
    in
    {
      options.programs.tun.profiles = mkOption {
        type = types.attrsOf profile;
        default = { };
        description = "Named local SSH forwards available to this user.";
      };

      config.assertions = [
        {
          assertion = lib.all (name: builtins.match "[a-zA-Z0-9_-]+" name != null) names;
          message = "tun profile names must contain only letters, digits, underscores and hyphens.";
        }
      ];

      config.home.packages = [
        (pkgs.writeShellApplication {
          name = "tun";
          runtimeInputs = [ pkgs.openssh ];
          text = ''
            profiles=(${lib.escapeShellArgs names})
            select_profile() {
              case "$1" in
                ${lib.concatStringsSep "\n" (lib.mapAttrsToList (name: p: ''
                  ${lib.escapeShellArg name})
                    target=${lib.escapeShellArg p.target}
                    port=${toString p.port}
                    ssh_port=${toString p.sshPort}
                    ;;
                '') profiles)}
                *) usage ;;
              esac
            }
          '' + self.data.read "programs/tun/tun.sh";
        })
      ];
    };
}
