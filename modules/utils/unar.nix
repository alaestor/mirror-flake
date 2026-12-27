{ lib, ... }:
let
  # NOTE(workaround): GNUstep Base needs two patches to configure with Clang 23: https://github.com/NixOS/nixpkgs/pull/607236
  unarFor = pkgs:
    let
      base = pkgs.gnustep-base;
      fixes = [
        (pkgs.fetchpatch {
          url = "https://github.com/gnustep/libs-base/commit/bace6f54fd5fb882cb3adc79c87cc82d5c6d9c70.patch";
          hash = "sha256-+dYOpMulyB2A4O2yILrE0EhrerEmhmN1jY4xwgdxcYo=";
        })
        (pkgs.fetchpatch {
          url = "https://github.com/gnustep/libs-base/commit/4a61eee44f537e5f83f68d447c29a6e5b6e40fdc.patch";
          hash = "sha256-f3v4JxHnUnIoyfecXx4B051OKyWXLLpHrUZbP9N4WYI=";
        })
      ];
      missing = lib.filter (p: !(lib.elem (toString p) (map toString base.patches))) fixes;
    in
    if base.version != "1.29.0" || missing == [ ] then pkgs.unar
    else pkgs.unar.override {
      gnustep-base = base.overrideAttrs (old: {
        patches = old.patches ++ missing;
      });
    };
in
{
  # Cover transitive users such as Bottles via patool, too.
  flake.overlays.unar-gnustep = _: prev: { unar = unarFor prev; };

  perSystem = { pkgs, ... }: {
    checks.unar-gnustep =
      assert lib.assertMsg ((unarFor pkgs).drvPath != pkgs.unar.drvPath) ''
        Good news: the GNUstep Base workaround for nixpkgs#607236 no longer applies.
        Verify stock unar builds, remove the overlay from hosts/{apc,lanser}/system.nix,
        and delete modules/utils/unar.nix (including this check).
      '';
      unarFor pkgs;
  };
}
