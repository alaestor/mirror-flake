/**
  armatus: laptop. Declares its host record: modules, capabilities, and
  the integrated Home Manager environment.
*/
{ config, inputs, ... }:
let
  hostFragments = config.flake.lib.importHostFragments "armatus";
in
{
  host.armatus = rec {
    description = "Laptop. Dell Precision 17 7720; 7820HQ+64GB, P5000+16GB, 512GB:NVMe.";
    primaryUser = "user";
    stateVersion = "26.11";
    capabilities.nixosAnywhere = true;

    userEnvironment.${primaryUser} = {
      mode = "integrated";
      modules = [
        inputs.self.modules.homeManager.jellium-desktop
        inputs.self.modules.homeManager.pgp
        inputs.self.modules.homeManager.git
        inputs.self.modules.homeManager.deepseek-harness
        inputs.self.modules.homeManager.alaestor
        inputs.self.modules.homeManager.alaestor-plasma
      ] ++ hostFragments.homeManager;
    };

    modules = (with inputs.self.modules.nixos; [
      tailnet-client
      kde
      auto-login
      yubikey
      hifi-audio
      inference
      jellium-desktop
      local-cache
      nas
      ssh-client
      ssh-host
      standard-disk
      workstation
    ])
    ++ hostFragments.nixos;
  };
}
