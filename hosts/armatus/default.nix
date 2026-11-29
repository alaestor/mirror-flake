{ fleet, inputs, ... }:
{
  nixos = [
    ./hardware.nix
    ./networking.nix
    (import ./system.nix { inherit inputs; ports = fleet.ports.armatus; })
  ];

  homeManager = [
    ./home/user.nix
  ];
}
