{ pkgs, ... }:
{
  name = "gc";
  enable = true;
  package = pkgs.writeShellApplication {
    name = "gc";
    runtimeInputs = [ pkgs.git ];
    text = ''
      if [ "$#" -eq 0 ]; then
        echo 'Usage: gc <commit message>' >&2
        exit 2
      fi
      exec git commit -m "$*"
    '';
  };
}
