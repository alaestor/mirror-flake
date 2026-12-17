{ fleet, inputs, ... }:
{
  nixos = [
    ./hardware.nix
    (import ./backups.nix { inherit (inputs) self; })
    inputs.self.modules.nixos.auto-login
    (import ./networking.nix { lan = fleet.lan; })
    (import ./system.nix {
      inherit inputs;
      tailnet = fleet.tailnets."0x04cc";
      lan = fleet.lan;
      ports = fleet.ports.lanser;
      sharedPorts = fleet.ports.shared;
      apcInferencePort = fleet.ports.apc.inference;
      armatusInferencePort = fleet.ports.armatus.inference;
    })
  ];

  homeManager = [
    ({ pkgs, ... }: {
      home.packages = [ pkgs.htop ];
      programs.bash.profileExtra = ''
        if [[ $- == *i* ]] && [[ "$(tty)" == /dev/tty1 ]]; then
          ${pkgs.htop}/bin/htop
        fi
      '';
    })
  ];
}
