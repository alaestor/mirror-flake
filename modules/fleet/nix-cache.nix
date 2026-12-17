/** Public cache identity shared by the signer and its clients. */
{ config, ... }:
let
  inherit (config.flake) fleet;
in
{
  flake.fleet.nixCache = {
    authority = "apc.${fleet.tailnets."0x04cc".dnsSuffix}";
    port = fleet.ports.apc.nix-cache;
    rotation = 1;
  };
}
