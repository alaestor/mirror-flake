{
  inputs,
  pkgs,
  system,
  ...
}:
let
  nixos = inputs.self.modules.nixos;
  lib = inputs.nixpkgs.lib;
  stubIdentity = {
    options.hostIdentity.primaryUser = lib.mkOption {
      type = lib.types.str;
      default = "tester";
    };
    config.system.stateVersion = "26.11";
  };
  evaluate =
    modules:
    inputs.nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        stubIdentity
        nixos.inference
      ]
      ++ modules;
    };

  disabled = (evaluate [ ]).config;
  localOnly = (
    evaluate [
      {
        inference.qwen38 = {
          enable = true;
          modelPath = "/models/local.gguf";
          preparedDir = "/packs/local";
        };
      }
    ]
  ).config;
  tailnet = (
    evaluate [
      {
        inference.qwen38 = {
          enable = true;
          host = "0.0.0.0";
          port = 8080;
          openFirewallInterface = "tailscale0";
          modelPath = "/models/qwen38-00001-of-00002.gguf";
          preparedDir = "/packs/qwen38";
          mmprojPath = "/models/mmproj.gguf";
          ctx = 32768;
          ramCapGib = 46;
          memoryMax = "54G";
          vramReserveMib = 2048;
          pleIo = "direct";
          environment.STRATA_DENSE_F32 = "1";
        };
      }
    ]
  ).config;

  tailnetUnit = tailnet.systemd.services.inferenix-qwen38;
  tailnetEnvFile = tailnet.services.inferenix.qwen38.resolvedEnvFile;
  tailnetExecStart = builtins.unsafeDiscardStringContext tailnetUnit.serviceConfig.ExecStart;
  tailnetEnvPath = builtins.unsafeDiscardStringContext (toString tailnetEnvFile);
  qwenBin = lib.findFirst (p: (p.name or "") == "qwen") null tailnet.environment.systemPackages;

  assertions = [
    {
      assertion = !disabled.services.inferenix.qwen38.enable;
      message = "inference feature enabled qwen38 service by default";
    }
    {
      assertion = !(lib.any (p: (p.name or "") == "qwen") disabled.environment.systemPackages);
      message = "disabled inference feature still installed the qwen helper";
    }
    {
      assertion =
        localOnly.services.inferenix.qwen38.enable
        && !(localOnly.networking.firewall.interfaces ? tailscale0)
        && localOnly.networking.firewall.allowedTCPPorts == [ ];
      message = "local-only inference unexpectedly opened firewall ports";
    }
    {
      assertion =
        tailnetUnit.wantedBy == [ ]
        && tailnetUnit.serviceConfig.Restart == "no"
        && tailnetUnit.serviceConfig.User == "tester"
        && tailnetUnit.serviceConfig.MemoryMax == "54G"
        && tailnetUnit.serviceConfig.MemorySwapMax == "0"
        && tailnetUnit.serviceConfig.LimitMEMLOCK == "infinity"
        && tailnetUnit.environment.STRATA_DENSE_F32 == "1";
      message = "tailnet qwen38 service policy did not match expected bounds and non-restarting lifecycle";
    }
    {
      assertion = lib.hasInfix "--env-file ${tailnetEnvPath}" tailnetExecStart;
      message = "qwen38 ExecStart did not pass the Nix-generated --env-file";
    }
    {
      assertion =
        tailnet.networking.firewall.interfaces.tailscale0.allowedTCPPorts == [ 8080 ]
        && tailnet.networking.firewall.allowedTCPPorts == [ ];
      message = "tailnet inference firewall opening was not confined to tailscale0";
    }
    {
      assertion =
        lib.hasInfix "inferenix-qwen38.service" tailnet.security.polkit.extraConfig
        && lib.hasInfix "\"tester\"" tailnet.security.polkit.extraConfig;
      message = "polkit rule did not scope unit control to the configured service user";
    }
    {
      assertion = qwenBin != null;
      message = "enabled inference feature did not install the qwen wrapper";
    }
  ];

  failures = map (result: result.message) (
    builtins.filter (result: !result.assertion) assertions
  );
in
pkgs.runCommand "inference-test"
  {
    nativeBuildInputs = [ pkgs.gnugrep ];
    passAsFile = [ "failureReport" ];
    failureReport = builtins.concatStringsSep "\n" failures;
  }
  ''
    if [[ -s "$failureReportPath" ]]; then
      cat "$failureReportPath" >&2
      exit 1
    fi
    grep -Fx 'INFERENIX_HOST_QWEN38=0.0.0.0' ${tailnetEnvFile}
    grep -Fx 'INFERENIX_PORT_QWEN38=8080' ${tailnetEnvFile}
    grep -Fx 'INFERENIX_PLE_IO_QWEN38=direct' ${tailnetEnvFile}
    grep -Fx 'INFERENIX_MMPROJ_QWEN38=/models/mmproj.gguf' ${tailnetEnvFile}
    [[ "$(${qwenBin}/bin/qwen env)" == "${tailnetEnvFile}" ]]
    if ${qwenBin}/bin/qwen bogus 2>/dev/null; then
      echo "qwen accepted unknown subcommand" >&2
      exit 1
    fi
    if ${qwenBin}/bin/qwen start unexpected-arg 2>/dev/null; then
      echo "qwen start accepted unexpected argument" >&2
      exit 1
    fi
    touch "$out"
  ''
