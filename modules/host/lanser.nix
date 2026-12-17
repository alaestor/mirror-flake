/**
  lanser: home server and public service host. Declares its host record:
  modules, capabilities, and the integrated Home Manager environment.
*/
{ config, inputs, ... }:
let
  hostFragments = config.flake.lib.importHostFragments "lanser";
in
{
  host.lanser = rec {
    description = "Home server and public service host.";
    primaryUser = "user";
    stateVersion = "24.11";
    capabilities.nixosAnywhere = true;

    userEnvironment.${primaryUser} = {
      mode = "integrated";
      modules = (with inputs.self.modules.homeManager; [
        standard-terminal
      ])
      ++ hostFragments.homeManager;
    };

    modules =
      (with inputs.self.modules.nixos; [
        agenix
        local-cache
        nas
        ssh-host
        standard-disk
        server-hardening
        tailnet-client
        telemetry-server
        serve-caddy
        domain-0x04
        domain-bokunopi
        domain-remotehost
        serve-torrenting
        serve-bitmagnet
      ])
      ++ hostFragments.nixos;
  };
}
