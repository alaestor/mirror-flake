{ pkgs, ... }:
{
  name = "gcas";
  enable = true;
  package = pkgs.writeShellApplication {
    name = "gcas";
    runtimeInputs = [ pkgs.git ];
    text = ''
      exec git commit --amend --no-edit "$@"
    '';
  };
}
