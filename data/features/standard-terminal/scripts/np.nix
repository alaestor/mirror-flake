{ pkgs, ... }:
{
  name = "np";
  enable = true;
  package = pkgs.writeShellApplication {
    name = "np";
    text = ''
      export NIX_SITE_SEARCH_COMMAND=np
      exec ${pkgs.python3}/bin/python3 ${../search.py} "$@"
    '';
  };
}
