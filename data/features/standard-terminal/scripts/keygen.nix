{ pkgs, ... }:
{
  name = "keygen";
  enable = true;
  package = pkgs.writeShellApplication {
    name = "keygen";
    text = ''
      exec ${pkgs.python3}/bin/python3 -I ${../keygen.py} "$@"
    '';
  };
}
