{ inputs, pkgs, ... }:
let
  inherit (inputs.self) data fleet;
  inherit (pkgs) lib;
  keys = data.vars.identities.ssh-initrd;
  target = host: key:
    let
      address = fleet.lan.reservations.${host};
      port = toString fleet.ports.${host}.ssh-initrd;
      knownHosts = pkgs.writeText "initrd-${host}-known-hosts" "[${address}]:${port} ${key}\n";
    in
    ''
      ${lib.escapeShellArg host})
        exec ssh -tt -S none -p ${port} -o StrictHostKeyChecking=yes \
          -o UserKnownHostsFile=${knownHosts} -o GlobalKnownHostsFile=none \
          ${lib.escapeShellArg "root@${address}"}
        ;;
    '';
in
{
  name = "ssh-initrd";
  enable = keys != { };
  package = pkgs.writeShellApplication {
    name = "ssh-initrd";
    runtimeInputs = [ pkgs.openssh ];
    text = ''
      usage() {
        echo 'Usage: ssh-initrd <host>'
        echo ${lib.escapeShellArg "Hosts: ${lib.concatStringsSep " " (builtins.attrNames keys)}"}
      }
      if [[ $# != 1 ]]; then
        usage >&2
        exit 2
      fi
      case "$1" in
        -h|--help) usage ;;
        ${lib.concatStrings (lib.mapAttrsToList target keys)}
        *) usage >&2; exit 2 ;;
      esac
    '';
  };
}
