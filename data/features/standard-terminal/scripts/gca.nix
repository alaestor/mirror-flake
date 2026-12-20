{ pkgs, ... }:
{
  name = "gca";
  enable = true;
  package = pkgs.writeShellApplication {
    name = "gca";
    runtimeInputs = [ pkgs.git ];
    text = ''
      if [ "$#" -eq 0 ]; then
        echo 'Usage: gca <commit message>' >&2
        exit 2
      fi
      exec git commit --amend -m "$*"
    '';
  };
}
