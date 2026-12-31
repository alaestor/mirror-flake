{ inputs, pkgs, isNixOnDroid, ... }:
let
  summary =
    if isNixOnDroid then
      inputs.self.lib.mkGitsummary pkgs
    else
      inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.gitsummary;
in
{
  name = "gs";
  enable = true;
  package = pkgs.writeShellApplication {
    name = "gs";
    text = ''
      exec ${summary}/bin/gitsummary "$@"
    '';
  };
}
