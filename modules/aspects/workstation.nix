/**
  Desktop aspect for a general-purpose workstation.

  This composes terminal, remote-access, and desktop application
  capabilities. Its NixOS module also carries the desktop AppArmor policies.
*/
{ inputs, ... }:
{
  flake.modules.nixos.workstation = {
    imports = with inputs.self.modules.nixos; [
      librewolf
      mpv
    ];
    userEnvironment.sharedModules = [ inputs.self.modules.homeManager.workstation ];
  };

  flake.modules.homeManager.workstation = {
    imports = [
      inputs.self.modules.homeManager.standard-terminal
      inputs.self.modules.homeManager.ssh-client
      inputs.self.modules.homeManager.librewolf
      inputs.self.modules.homeManager.discord
      inputs.self.modules.homeManager.mpv
    ];

    programs.home-manager.enable = true;
  };
}
