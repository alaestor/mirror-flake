{ pkgs, ... }:
{
  name = "no";
  enable = true;
  package = pkgs.writeShellApplication {
    name = "no";
    text = ''
      export NIX_SITE_SEARCH_COMMAND=no
      exec ${pkgs.python3}/bin/python3 ${../search.py} "$@"
    '';
  };
}
