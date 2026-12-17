/** Declares the stable and unstable Home Manager flake inputs, tracking the matching nixpkgs channels. */
{ config, ... }:
{

  nucleus.inputs = {
    stable-home-manager = {
      url = "github:nix-community/home-manager/release-${config.flake.fleet.channels.stable}";
      inputs.nixpkgs.follows = "stable-nixpkgs";
    };
    unstable-home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "unstable-nixpkgs";
    };
  };
}
