{ inputs, pkgs, system }:
let
  nixos = inputs.self.modules.nixos;
  harness = import ./serve-contract.nix { inherit inputs system; };
  # Both modules must see the same inventory: only rotation 1 exists.
  cacheSelf = inputs.self // {
    secrets.nixStoreSigning = name: {
      exists = name == "cache.example.test-1";
      subpath = "${name}.nsk.age";
      file = pkgs.writeText "${name}.nsk.age" "fixture, never decrypted";
    };
  };
  signingModule = (import "${inputs.self}/modules/features/nix-store-signing.nix" {
    inherit inputs;
    self = cacheSelf;
  }).flake.modules.nixos.nix-store-signing;
  cacheService = (import "${inputs.self}/modules/serve/services/nix-cache.nix" {
    self = cacheSelf;
    inputs = inputs // { self.modules.nixos = nixos // { nix-store-signing = signingModule; }; };
  }).flake.modules.nixos.serve-nix-cache;
  cacheModule = {
    imports = [ cacheService inputs.self.lib.hostIdentityModule ];
    hostIdentity = { name = "fixture"; primaryUser = "fixture"; };
    users.users.fixture.isNormalUser = true;
  };
  cache = overrides: harness.evaluate [
    cacheModule
    { serve.nix-cache = { enable = true; authority = "cache.example.test"; }; }
    overrides
  ];
in
{ inherit cacheModule cache; }
