{...}: {
  /**
    Generates a self-contained repository status report from scoped TODO,
    warning, and note comments, grouped by scope or directory and filtered by
    marker, scope, inline `#tag`, or search query.

    Ignores README files, case-insensitively, to avoid counting annotations
    copied into generated documentation.

    Run from the flake root with `nix run .#mkstatus`.
  */
  perSystem = {
    pkgs,
    lib,
    ...
  }: let
    name = "mkstatus";
    package = pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [pkgs.git pkgs.nushell pkgs.ripgrep];
      text = ''
        exec ${lib.getExe pkgs.nushell} ${./mkstatus.nu} \
          --template ${./template.html} "$@"
      '';
    };
  in {
    packages.${name} = package;
    checks.${name} = pkgs.runCommand "${name}-test" {
      nativeBuildInputs = [pkgs.git pkgs.nushell pkgs.quickjs pkgs.ripgrep];
    } ''
      nu ${./test.nu} ${./mkstatus.nu} ${./template.html}
      touch $out
    '';
    apps.${name} = {
      meta.description = "Generate a repository TODO, warning, and note status report";
      program = lib.getExe package;
    };
  };
}
