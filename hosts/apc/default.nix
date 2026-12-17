{ fleet, inputs, ... }:
{
  nixos = [
    ./hardware.nix
    ./apparmor.nix
    ./remapper.nix
    (import ./printing.nix { port = fleet.ports.apc.cups; })
    (import ./networking.nix {
      inherit inputs;
      lan = fleet.lan;
      tailnet = fleet.tailnets."0x04cc";
      ports = fleet.ports.apc;
    })
    (import ./system.nix {
      inherit (fleet) nixCache;
      inherit inputs;
      lan = fleet.lan;
      ports = fleet.ports.apc;
    })
  ];

  homeManager = [
    ./home/plasma.nix
    (import ./home/user.nix {
      inherit inputs;
      tailnet = fleet.tailnets."0x04cc";
    })
  ];
}
