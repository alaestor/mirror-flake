{ inputs, ports }:
{ config, pkgs, ... }:
let
  username = config.hostIdentity.primaryUser;
  qwenImageQ4 = {
    enableImages = true;
    imageModelPath = "/home/${username}/Documents/llm/qwen-image/AtomicChat/Qwen-Image-2.1-Turbo-AD-Q4_K.gguf";
    imageVaePath = "/home/${username}/Documents/llm/qwen-image/unsloth/qwen_image_2.1_vae_bf16.safetensors";
    imageLlmPath = "/home/${username}/Documents/llm/qwen-image/AtomicChat/Qwen-Image-2.1-Turbo-Uncensored-AD-Q4_K.gguf";
    imageOffload = true;
    imageVaeTiling = true;
  };
in
{
  inference = {
    defaultModel = "qwen4";

    qwen4 = qwenImageQ4 // {
      enable = true;
      backend = "cuda";
      gpuArch = "61";
      cudaPackages = pkgs.cudaPackages_12_8;
      experimentalSm60 = true;
      imageGpuPolicy = "shrink";
      host = "0.0.0.0";
      port = ports.inference;
      openFirewallInterface = "tailscale0";
      allowedHosts = [ "armatus.tailnet.0x04.cc" ];
      modelPath = "/home/${username}/Documents/llm/qwen4/ukisai/Swift-Qwen4-35B-A3B-GSQ-RCO-IQ3_S-00001-of-00002.gguf";
      pleModelPath = "/home/${username}/Documents/llm/qwen4/ISTA-DASLab/Qwen4-35B-A3B-ngram-BF16.gguf";
      preparedDir = "/home/${username}/.local/share/inferenix/swift-qwen4-iq3s";
      mmprojPath = "/home/${username}/Documents/llm/qwen4/ukisai/mmproj-Qwen4-35B-A3B-BF16.gguf";
      mtpSource = "/home/${username}/Documents/llm/qwen4/ukisai/Swift-Qwen4-35B-A3B-GSQ-RCO-IQ3_S-00001-of-00002.gguf";
      modelName = "swift-qwen4-35b-a3b-iq3s";
      visionThreads = 4;
      ctx = 180224;
      kv = "int8";
      prefill = 4096;
      vramReserveMib = 1024;
      pleIo = "direct";
      spec = 3;
      useMtp = true;
      extraSettings = {
        INFERENIX_SPEC_MIN_P_QWEN4 = "0.5";
        INFERENIX_SPEC_COST_QWEN4 = 1;
      };
      memoryMax = "48G";
    };

    qwen38 = qwenImageQ4 // {
      enable = true;
      backend = "cuda";
      gpuArch = "61";
      cudaPackages = pkgs.cudaPackages_12_8;
      experimentalSm60 = true;
      host = "0.0.0.0";
      port = ports.inference;
      openFirewallInterface = "tailscale0";
      modelPath = "/home/${username}/Documents/llm/qwen38/ukisai/Swift-Qwen3.8-Flash-Next-GSQ-RCO-IQ3_S-00001-of-00002.gguf";
      preparedDir = "/home/${username}/.local/share/unbiased-strata/swift-1.5-qwen38-iq3s";
      mmprojPath = "/home/${username}/Documents/llm/qwen38/ukisai/mmproj-Swift-Qwen3.8-Flash-Next-BF16.gguf";
      ctx = 180224;
      ramCapGib = 44;
      memoryMax = "54G";
      vramReserveMib = 1024;
      pleIo = "direct";
      extraSettings = {
        INFERENIX_ALLOWED_HOSTS_QWEN38 = "armatus.tailnet.0x04.cc";
        INFERENIX_VISION_THREADS_QWEN38 = 4;
      };
      environment = {
        STRATA_DENSE_F32 = "1";
        STRATA_ADAPT_MID = "0";
      };
    };

    qwenimage21 = {
      enable = true;
      backend = "cuda";
      gpuArch = "61";
      cudaPackages = pkgs.cudaPackages_12_8;
      host = "0.0.0.0";
      port = ports.inference;
      openFirewallInterface = "tailscale0";
      inherit (qwenImageQ4)
        imageModelPath
        imageVaePath
        imageLlmPath
        imageOffload
        imageVaeTiling
        ;
      imageLlmVisionPath = "/home/${username}/Documents/llm/qwen-image/AtomicChat/mmproj-Qwen-Image-2.1-Turbo-Uncensored-BF16.gguf";
    };
  };

  ssh-host = {
    port = ports.ssh;
    allowUsers = [ username ];
    authorizedKeys = [ inputs.self.data.vars.sshClientPublicKeys.apc ];
    initrd = {
      enable = true;
      port = ports.ssh-initrd;
    };
  };

  services.tailscale.port = ports.tailscale;
  # The administrative stubs are not encrypted to this host.
  yubikey.administrativeStubs.enable = false;

  telemetry = {
    alloyHttpPort = ports.alloy-http;
    metricsBackendPort = ports.node-exporter;
  };

  standard-disk.impermanence = {
    # INTENTIONAL/TEMPORARY: disabled while this host is still being set up;
    # confirmed with the owner, not an oversight. Re-enable (`true`) once
    # armatus's install is finished.
    enable = false; # true;
    persist.users.${username}.directories = [ ".ssh" ];
  };

  # The NAS feature marks these mounts `nofail`, so an unavailable NAS never
  # becomes a boot dependency.
  nas = {
    cauldron.enable = true;
    vault.enable = true;
    pocket.enable = true;
  };

  users.users.${username} = {
    isNormalUser = true;
    description = username;
    extraGroups = [
      "networkmanager"
      "wheel"
      "systemd-journal"
    ];
    # INTENTIONAL/TEMPORARY: public bootstrap credential, confirmed with the
    # owner. World-readable in the Nix store; replace it immediately after
    # install, same caveat as impermanence above.
    initialPassword = "changeme";
  };
}
