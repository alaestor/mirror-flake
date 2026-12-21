{ inputs, pkgs, ... }:
{
  name = "np";
  enable = true;
  package = pkgs.writeShellApplication {
    name = "np";
    text = ''
      exec ${inputs.unstable-nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}.nix-search-cli}/bin/nix-search --max-results 10 --channel=unstable "$@"
    '';
  };
}
