# Loopback-only service shared by the browser check and interactive preview.
{ inputs, system, keys }:
let
  fixture = (inputs.nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      inputs.self.modules.nixos.serve-stream
      {
        serve.stream = {
          enable = true;
          keysFile = "/run/secrets/fixture";
          port = 18089;
          signalingPort = 18889;
          apiPort = 19997;
          mediaPort = 18189;
        };
      }
    ];
  }).config.systemd.services.stream.serviceConfig;
in
builtins.replaceStrings [ "%d/keys" ] [ keys ] fixture.ExecStart
