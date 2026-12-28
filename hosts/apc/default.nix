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
    (let
      lanser = {
        target = "user@lanser.${fleet.tailnets."0x04cc".dnsSuffix}";
        sshPort = fleet.ports.lanser.ssh;
      };
    in {
      programs.tun.profiles = {
        i2p = lanser // { port = fleet.ports.lanser.i2pd-sam; };
        i2p-console = lanser // { port = fleet.ports.lanser.i2pd-console; };
      };
    })
    ./home/plasma.nix
    (import ./home/user.nix {
      inherit inputs;
      tailnet = fleet.tailnets."0x04cc";
    })
  ];
}
