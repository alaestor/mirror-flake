{
  pkgs,
  tailnetDomain ? null,
  ...
}:
let
  lib = pkgs.lib;
in
{
  name = "ts-sock";
  enable = tailnetDomain != null;
  package = pkgs.writeShellApplication {
    name = "ts-sock";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssh
    ];
    text = ''
      TAILNET_DOMAIN=${lib.escapeShellArg (if tailnetDomain == null then "" else tailnetDomain)}
      ${builtins.readFile ./ts-sock.sh}
    '';
  };
}
