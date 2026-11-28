{
  inputs,
  pkgs,
  system,
  ...
}:
let
  nixos = inputs.self.modules.nixos;
  lib = inputs.nixpkgs.lib;
  evaluate = modules: inputs.nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      nixos.steam-gaming
      nixos.global-config
      nixos.server-hardening
    ] ++ modules;
  };

  disabled = (evaluate [ ]).config;
  ordinary = (evaluate [ { steam-gaming.enable = true; } ]).config;
  enabled = (evaluate [ {
    steam-gaming = {
      enable = true;
      remotePlay.openFirewall = true;
      suppressCrashReports = true;
    };
  } ]).config;

  assertions = [
    {
      assertion = !disabled.programs.steam.enable;
      message = "steam-gaming unexpectedly enabled Steam by default";
    }
    {
      assertion = !(lib.elem "split_lock_detect=off" disabled.boot.kernelParams);
      message = "disabled Steam changed split-lock detection";
    }
    {
      assertion = lib.all (argument: lib.elem argument ordinary.boot.kernelParams) [
        "split_lock_detect=off"
        "ipv6.disable=1"
        "slab_nomerge"
      ] && ordinary.boot.kernel.sysctl."kernel.split_lock_mitigate" == 0;
      message = "Steam split-lock settings did not compose with fleet and hardening defaults";
    }
    {
      assertion = ordinary.programs.steam.enable
        && !ordinary.programs.steam.remotePlay.openFirewall
        && !(ordinary.systemd.user.services ? preventSteamDumps)
        && !(inputs.nixpkgs.lib.hasInfix "crash.steampowered.com" ordinary.networking.extraHosts);
      message = "ordinary Steam activation applied opt-in ingress or crash suppression";
    }
    {
      assertion = enabled.programs.steam.enable && enabled.programs.steam.remotePlay.openFirewall;
      message = "steam-gaming did not enable Steam and Remote Play ingress";
    }
    {
      assertion = inputs.nixpkgs.lib.hasInfix "0.0.0.0 crash.steampowered.com" enabled.networking.extraHosts;
      message = "steam-gaming did not suppress Steam crash-report uploads";
    }
    {
      assertion =
        enabled.systemd.user.services ? preventSteamDumps
        && enabled.systemd.user.services.preventSteamDumps.wantedBy == [ "default.target" ];
      message = "steam-gaming did not suppress local Steam crash dumps";
    }
  ];

  failures = map (result: result.message) (
    builtins.filter (result: !result.assertion) assertions
  );
in
pkgs.runCommand "steam-gaming-test"
  {
    passAsFile = [ "failureReport" ];
    failureReport = builtins.concatStringsSep "\n" failures;
  }
  ''
    if [[ -s "$failureReportPath" ]]; then
      cat "$failureReportPath" >&2
      exit 1
    fi
    touch "$out"
  ''
