{ inputs, pkgs, ... }:
let
  # These outputs aren't covered by Nix's native NixOS configuration check.
  activationPaths = builtins.mapAttrs (_: home: home.activationPackage.drvPath);
in
builtins.deepSeq [
  (activationPaths inputs.self.homeConfigurations)
  (activationPaths inputs.self.nixOnDroidConfigurations)
] (pkgs.runCommand "activation-outputs" { } ''touch "$out"'')
