{ fleet, ... }:
let
  tailnet = fleet.tailnets."0x04cc";
in
{
  nixOnDroid = [
    (import ./system.nix {
      inherit tailnet;
      ports = fleet.ports.noblesse;
      builderSshPort = fleet.ports.apc.ssh;
    })
  ];
  homeManager = [
    {
      programs.tun.profiles.ds = {
        target = "user@apc.${tailnet.dnsSuffix}";
        sshPort = fleet.ports.apc.ssh;
        port = fleet.ports.shared.deepseek-web;
      };
    }
  ];
}
