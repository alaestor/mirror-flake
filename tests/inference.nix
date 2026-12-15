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
  localOnly =
    (evaluate [
      {
        inference.qwen38 = {
          enable = true;
          modelPath = "/models/local.gguf";
          preparedDir = "/packs/local";
        };
      }
    ]).config;
  dual =
    (evaluate [
      {
        inference = {
          defaultModel = "qwen4";
          qwen4 = {
            enable = true;
            host = "0.0.0.0";
            port = 8080;
            openFirewallInterface = "tailscale0";
            allowedHosts = [
              "armatus.tailnet.0x04.cc"
              "inference.local"
            ];
            modelPath = "/models/Qwen4-35B-A3B-UD-Q6_K_XL-00001-of-00002.gguf";
            preparedDir = "/packs/qwen4";
            mmprojPath = "/models/mmproj-BF16.gguf";
            visionThreads = 4;
            ctx = 180224;
            kv = "int8";
            vramReserveMib = 1024;
            pleIo = "direct";
            spec = 4;
            useMtp = false;
            modelName = "qwen4-35b-a3b-q6kxl";
            enableImages = true;
            imageModelPath = "/models/Qwen-Image-2.1-Turbo-AD-Q4_K.gguf";
            imageVaePath = "/models/qwen_image_2.1_vae_bf16.safetensors";
            imageLlmPath = "/models/Qwen-Image-2.1-Turbo-Uncensored-AD-Q4_K.gguf";
            imageOffload = true;
            imageVaeTiling = true;
            memoryMax = "48G";
          };
          qwen38 = {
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
            modelName = "qwen38-flash-iq3s";
            environment.STRATA_DENSE_F32 = "1";
          };
          qwenimage21 = {
            enable = true;
            host = "0.0.0.0";
            port = 8080;
            openFirewallInterface = "tailscale0";
            imageModelPath = "/models/Qwen-Image-2.1-Turbo-AD-Q4_K.gguf";
            imageVaePath = "/models/qwen_image_2.1_vae_bf16.safetensors";
            imageLlmPath = "/models/Qwen-Image-2.1-Turbo-Uncensored-AD-Q4_K.gguf";
            imageLlmVisionPath = "/models/mmproj-Qwen-Image-2.1-Turbo-Uncensored-BF16.gguf";
            imageOffload = true;
            imageVaeTiling = true;
          };
        };
      }
    ]).config;

  q38Unit = dual.systemd.services.inferenix-qwen38;
  q4Unit = dual.systemd.services.inferenix-qwen4;
  q21Unit = dual.systemd.services.inferenix-qwenimage21;
  q38ConfigFile = dual.services.inferenix.qwen38.resolvedConfigFile;
  q4ConfigFile = dual.services.inferenix.qwen4.resolvedConfigFile;
  q21ConfigFile = dual.services.inferenix.qwenimage21.resolvedConfigFile;
  q38ExecStart = builtins.unsafeDiscardStringContext q38Unit.serviceConfig.ExecStart;
  q4ExecStart = builtins.unsafeDiscardStringContext q4Unit.serviceConfig.ExecStart;
  q21ExecStart = builtins.unsafeDiscardStringContext q21Unit.serviceConfig.ExecStart;
  q38ConfigPath = builtins.unsafeDiscardStringContext (toString q38ConfigFile);
  q4ConfigPath = builtins.unsafeDiscardStringContext (toString q4ConfigFile);
  q21ConfigPath = builtins.unsafeDiscardStringContext (toString q21ConfigFile);
  inferenceBin = lib.findFirst (
    p: (p.name or "") == "inference"
  ) null dual.environment.systemPackages;
  localOnlyBin = lib.findFirst (
    p: (p.name or "") == "inference"
  ) null localOnly.environment.systemPackages;

  assertions = [
    {
      assertion =
        !disabled.services.inferenix.qwen38.enable
        && !disabled.services.inferenix.qwen4.enable
        && !disabled.services.inferenix.qwenimage21.enable;
      message = "inference feature enabled a service by default";
    }
    {
      assertion = !(lib.any (p: (p.name or "") == "inference") disabled.environment.systemPackages);
      message = "disabled inference feature still installed the inference helper";
    }
    {
      assertion =
        localOnly.services.inferenix.qwen38.enable
        && !localOnly.services.inferenix.qwen4.enable
        && !(localOnly.networking.firewall.interfaces ? tailscale0)
        && localOnly.networking.firewall.allowedTCPPorts == [ ];
      message = "local-only inference unexpectedly opened firewall ports or enabled qwen4";
    }
    {
      assertion =
        q38Unit.wantedBy == [ ]
        && q38Unit.serviceConfig.Restart == "no"
        && q38Unit.serviceConfig.User == "tester"
        && q38Unit.serviceConfig.MemoryMax == "54G"
        && q38Unit.serviceConfig.MemorySwapMax == "0"
        && q38Unit.serviceConfig.LimitMEMLOCK == "infinity"
        && q38Unit.environment.STRATA_DENSE_F32 == "1"
        && builtins.elem "inferenix-qwen4.service" q38Unit.conflicts;
      message = "qwen38 service policy or mutual-exclusion conflict did not match expected values";
    }
    {
      assertion =
        q4Unit.wantedBy == [ ]
        && q4Unit.serviceConfig.Restart == "no"
        && q4Unit.serviceConfig.User == "tester"
        && q4Unit.serviceConfig.MemoryMax == "48G"
        && q4Unit.serviceConfig.MemorySwapMax == "0"
        && q4Unit.serviceConfig.LimitMEMLOCK == "infinity"
        && q4Unit.serviceConfig.RuntimeDirectory == "inferenix-qwen4"
        && builtins.elem "inferenix-qwen38.service" q4Unit.conflicts
        && builtins.elem "inferenix-qwenimage21.service" q4Unit.conflicts;
      message = "qwen4 service policy or mutual-exclusion conflict did not match expected values";
    }
    {
      assertion =
        q21Unit.wantedBy == [ ]
        && q21Unit.serviceConfig.Restart == "no"
        && q21Unit.serviceConfig.User == "tester"
        && q21Unit.serviceConfig.MemoryMax == "24G"
        && q21Unit.serviceConfig.MemorySwapMax == "0"
        && q21Unit.serviceConfig.PrivateTmp == true
        && q21Unit.serviceConfig.RuntimeDirectory == "inferenix-qwenimage21"
        && builtins.elem "inferenix-qwen4.service" q21Unit.conflicts
        && builtins.elem "inferenix-qwen38.service" q21Unit.conflicts;
      message = "qwenimage21 service policy or mutual-exclusion conflict did not match expected values";
    }
    {
      assertion =
        lib.hasInfix "--config ${q38ConfigPath}" q38ExecStart
        && lib.hasInfix "--config ${q4ConfigPath}" q4ExecStart
        && lib.hasInfix "--config ${q21ConfigPath}" q21ExecStart;
      message = "ExecStart did not pass the Nix-generated --config for all models";
    }
    {
      assertion =
        dual.networking.firewall.interfaces.tailscale0.allowedTCPPorts == [ 8080 ]
        && dual.networking.firewall.allowedTCPPorts == [ ];
      message = "tailnet inference firewall opening was not deduplicated and confined to tailscale0";
    }
    {
      assertion =
        lib.hasInfix "inferenix-qwen38.service" dual.security.polkit.extraConfig
        && lib.hasInfix "inferenix-qwen4.service" dual.security.polkit.extraConfig
        && lib.hasInfix "inferenix-qwenimage21.service" dual.security.polkit.extraConfig
        && lib.hasInfix "\"tester\"" dual.security.polkit.extraConfig;
      message = "polkit rules did not cover all units for the configured service user";
    }
    {
      assertion = dual.services.inferenix.qwen4.enableImages && !dual.services.inferenix.qwen38.enableImages;
      message = "enableImages did not propagate selectively to qwen4";
    }
    {
      assertion = inferenceBin != null && localOnlyBin != null;
      message = "enabled inference feature did not install the inference wrapper";
    }
  ];

  failures = map (result: result.message) (builtins.filter (result: !result.assertion) assertions);
in
pkgs.runCommand "inference-test"
  {
    nativeBuildInputs = [
      pkgs.gnugrep
      pkgs.coreutils
    ];
    passAsFile = [ "failureReport" ];
    failureReport = builtins.concatStringsSep "\n" failures;
  }
  ''
    if [[ -s "$failureReportPath" ]]; then
      cat "$failureReportPath" >&2
      exit 1
    fi
    grep -Fx 'config_version = "1.0.0"' ${q38ConfigFile}
    grep -Fx 'host = "0.0.0.0"' ${q38ConfigFile}
    grep -Fx 'ple_io = "direct"' ${q38ConfigFile}
    grep -Fx 'model_name = "qwen38-flash-iq3s"' ${q38ConfigFile}
    grep -Fx 'kv = "int8"' ${q4ConfigFile}
    grep -Fx 'mmproj = "/models/mmproj-BF16.gguf"' ${q4ConfigFile}
    grep -Fx 'use_mtp = false' ${q4ConfigFile}
    grep -Fx 'model_name = "qwen4-35b-a3b-q6kxl"' ${q4ConfigFile}
    grep -Fx 'allowed_hosts = [ "armatus.tailnet.0x04.cc", "inference.local" ]' ${q4ConfigFile}
    grep -Fx 'model = "/models/Qwen-Image-2.1-Turbo-AD-Q4_K.gguf"' ${q4ConfigFile}
    grep -Fx 'vae = "/models/qwen_image_2.1_vae_bf16.safetensors"' ${q4ConfigFile}
    grep -Fx 'llm = "/models/Qwen-Image-2.1-Turbo-Uncensored-AD-Q4_K.gguf"' ${q4ConfigFile}
    grep -Fx 'offload = true' ${q4ConfigFile}
    grep -Fx 'vae_tiling = true' ${q4ConfigFile}
    grep -Fx 'host = "0.0.0.0"' ${q21ConfigFile}
    grep -Fx 'model = "/models/Qwen-Image-2.1-Turbo-AD-Q4_K.gguf"' ${q21ConfigFile}
    grep -Fx 'vae_tiling = true' ${q21ConfigFile}
    grep -Fx 'llm_vision = "/models/mmproj-Qwen-Image-2.1-Turbo-Uncensored-BF16.gguf"' ${q21ConfigFile}
    if grep -q 'vae_tiling' ${q38ConfigFile}; then
      echo "qwen38 unexpectedly emitted image VAE tiling" >&2
      exit 1
    fi

    # Default model is qwen4 when multiple are enabled; single-model host falls back to qwen38
    [[ "$(${inferenceBin}/bin/inference config)" == "${q4ConfigFile}" ]]
    [[ "$(${inferenceBin}/bin/inference config qwen4)" == "${q4ConfigFile}" ]]
    [[ "$(${inferenceBin}/bin/inference config qwen38)" == "${q38ConfigFile}" ]]
    [[ "$(${inferenceBin}/bin/inference config qwenimage21)" == "${q21ConfigFile}" ]]
    [[ "$(${localOnlyBin}/bin/inference config)" == "${localOnly.services.inferenix.qwen38.resolvedConfigFile}" ]]
    if ${inferenceBin}/bin/inference prepare qwenimage21 2>/dev/null; then
      echo "inference prepare should fail cleanly for qwenimage21" >&2
      exit 1
    fi

    # Reject unknown commands, unknown models, and extra arguments
    if ${inferenceBin}/bin/inference bogus 2>/dev/null; then
      echo "inference accepted unknown subcommand" >&2
      exit 1
    fi
    if ${inferenceBin}/bin/inference config nonexistent 2>/dev/null; then
      echo "inference accepted unknown model" >&2
      exit 1
    fi
    if ${inferenceBin}/bin/inference start qwen4 extra-arg 2>/dev/null; then
      echo "inference start accepted unexpected extra argument" >&2
      exit 1
    fi

    # Verify runtime mutual-exclusion gate with a stubbed systemctl
    tmp=$(mktemp -d)
    cat > "$tmp/systemctl" <<'EOF'
    #!${pkgs.bash}/bin/bash
    set -euo pipefail
    state_file=$FAKE_STATE
    log_file=$FAKE_LOG
    case "$1" in
      is-active)
        if [[ $2 == --quiet ]]; then unit=$3; else unit=$2; fi
        active=$(cat "$state_file" 2>/dev/null || true)
        if [[ $active == "$unit" ]]; then
          [[ $2 == --quiet ]] || echo active
          exit 0
        fi
        [[ $2 == --quiet ]] || echo inactive
        exit 3
        ;;
      start)
        echo "start $2" >> "$log_file"
        printf '%s' "$2" > "$state_file"
        ;;
      stop)
        echo "stop $2" >> "$log_file"
        : > "$state_file"
        ;;
      restart)
        echo "restart $2" >> "$log_file"
        printf '%s' "$2" > "$state_file"
        ;;
    esac
    EOF
    chmod +x "$tmp/systemctl"

    # Patch a temp copy of inference so our stub systemctl sits first on PATH
    sed "s|^export PATH=|export PATH=\"$tmp\":|" ${inferenceBin}/bin/inference > "$tmp/inference"
    chmod +x "$tmp/inference"

    export FAKE_STATE="$tmp/active"
    export FAKE_LOG="$tmp/log"
    : > "$FAKE_STATE"
    : > "$FAKE_LOG"

    # Default start launches qwen4
    "$tmp/inference" start >/dev/null
    [[ "$(cat "$FAKE_STATE")" == "inferenix-qwen4.service" ]]

    # Starting qwen38 while qwen4 is active must fail!
    if "$tmp/inference" start qwen38 2>/dev/null; then
      echo "inference allowed starting qwen38 while qwen4 was active" >&2
      exit 1
    fi

    # Default stop stops the active model (qwen4)
    "$tmp/inference" stop >/dev/null
    [[ -z "$(cat "$FAKE_STATE")" ]]

    # Now starting qwen38 succeeds, and default start (qwen4) is gated
    "$tmp/inference" start qwen38 >/dev/null
    [[ "$(cat "$FAKE_STATE")" == "inferenix-qwen38.service" ]]
    if "$tmp/inference" start 2>/dev/null; then
      echo "inference allowed starting default qwen4 while qwen38 was active" >&2
      exit 1
    fi

    # Default stop stops the active qwen38
    "$tmp/inference" stop >/dev/null
    [[ -z "$(cat "$FAKE_STATE")" ]]

    rm -rf "$tmp"
    touch "$out"
  ''
