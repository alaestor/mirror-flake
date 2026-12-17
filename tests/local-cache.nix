{ inputs, pkgs, ... }:
let
  inherit (pkgs) lib;
  # Only rotation 2 has a public key. Neither client may retain it at rotation 3.
  strings = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
  client = rotation: class:
    let
      modules = (import "${inputs.self}/modules/features/local-cache.nix" {
        inherit lib;
        self = {
          fleet.nixCache = { authority = "cache.example.test"; port = 12345; inherit rotation; };
          data = {
            inherit (inputs.self.data) vars;
            path = name:
              if name == "identities/nix-store-signing/cache.example.test-2.nsk.pub"
              then ./local-cache/rotation-2.pub
              else ./local-cache/missing.pub;
          };
        };
      }).flake.modules;
    in
    (lib.evalModules {
      modules = [
        modules.${class}.local-cache
        {
          options.nix = if class == "nixos" then {
            settings = { substituters = strings; trusted-public-keys = strings; };
          } else { substituters = strings; trustedPublicKeys = strings; };
          options.warnings = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
        }
      ];
    }).config;
  url = "http://cache.example.test:12345";
  key = lib.removeSuffix "\n" (builtins.readFile ./local-cache/rotation-2.pub);
  nixos = (client 2 "nixos").nix.settings;
  droid = (client 2 "nixOnDroid").nix;
in
assert nixos.substituters == [ url ] && nixos.trusted-public-keys == [ key ];
assert droid.substituters == [ url ] && droid.trustedPublicKeys == [ key ];
assert builtins.all (class:
  let missing = client 3 class;
  in missing.warnings != [ ] && (missing.nix.settings or missing.nix).substituters == [ ]
    && (missing.nix.settings.trusted-public-keys or missing.nix.trustedPublicKeys) == [ ]
) [ "nixos" "nixOnDroid" ];
pkgs.runCommand "local-cache-rotation" { } ''touch "$out"''
