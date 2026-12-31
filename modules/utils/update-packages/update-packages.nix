/**
  Update and build opted-in local packages without refreshing flake inputs.
*/
{
  perSystem =
    {
      pkgs,
      lib,
      self',
      ...
    }:
    let
      name = "update-packages";
      candidates = lib.filterAttrs (_: pkg: pkg.passthru.updatePackage or false) self'.packages;
      upstream = builtins.attrNames (builtins.intersectAttrs candidates pkgs);
      flags =
        pkg:
        let
          version = lib.getVersion pkg;
          branch = lib.hasInfix "-unstable-" version;
          prerelease =
            builtins.match ".*(alpha|beta|canary|m[0-9]+|nightly|prerelease|preview|rc).*" version != null;
        in
        lib.optional (pkg.passthru.useUpdateScript or false) "--use-update-script"
        ++ lib.optional branch "--version=branch"
        ++ lib.optional (!branch && prerelease) "--version=unstable"
        ++ lib.optionals (pkg.passthru ? updateVersionRegex) [
          "--version-regex"
          pkg.passthru.updateVersionRegex
        ]
        ++ lib.concatMap (dep: [
          "--custom-dep"
          dep
        ]) (pkg.passthru.updateCustomDeps or [ ]);

      updater = pkgs.writeShellApplication {
        inherit name;
        runtimeInputs = with pkgs; [
          coreutils
          git
          gnugrep
          nix
          nix-update
        ];
        text = ''
          export NIX_PATH=nixpkgs=${pkgs.path}
          candidates=(${lib.escapeShellArgs (builtins.attrNames candidates)})
          ${lib.optionalString (upstream != [ ]) ''
            echo "Review matching names in pinned nixpkgs: ${lib.concatStringsSep ", " upstream}" >&2
          ''}
          update_source() {
            case "$1" in
              ${lib.concatStringsSep "\n" (
                lib.mapAttrsToList (key: pkg: ''
                  ${lib.escapeShellArg key})
                    nix-update --flake "$1" ${lib.escapeShellArgs (flags pkg)} "''${extra[@]}" ;;
                '') candidates
              )}
            esac
          }
        ''
        + builtins.readFile ./update-packages.sh;
      };
    in
    {
      apps.${name} = {
        program = lib.getExe updater;
        meta.description = "Update and build local packages against the current lock";
      };
      checks.${name} = pkgs.runCommand "update-packages-test" { } ''
        bash ${./test.sh} ${lib.getExe updater}
        touch "$out"
      '';
    };
}
