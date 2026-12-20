{ inputs, pkgs, ... }:
{
  name = "gs";
  enable = true;
  package = pkgs.writeShellApplication {
    name = "gs";
    text = ''
      exec ${inputs.alpkgs.lib.mkGitsummary pkgs}/bin/gitsummary "$@"
    '';
  };
}
