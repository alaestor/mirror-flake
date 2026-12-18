{ inputs, ports }:
{ config, pkgs, ... }:
let
  username = config.hostIdentity.primaryUser;
  inferenixConfig = inputs.self.data.path "features/inference/inferenix-armatus.toml";
in
{
  security.apparmor.enable = true;

  inference = {
    defaultModel = "qwen4";

    qwen4 = {
      enable = true;
      backend = "cuda";
      gpuArch = "61";
      cudaPackages = pkgs.cudaPackages_12_8;
      experimentalSm60 = true;
      enableImages = true;
      configFile = inferenixConfig;
      port = ports.inference;
      openFirewallInterface = "tailscale0";
      memoryMax = "48G";
    };

    qwen38 = {
      enable = true;
      backend = "cuda";
      gpuArch = "61";
      cudaPackages = pkgs.cudaPackages_12_8;
      experimentalSm60 = true;
      enableImages = true;
      configFile = inferenixConfig;
      port = ports.inference;
      openFirewallInterface = "tailscale0";
      memoryMax = "54G";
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
      configFile = inferenixConfig;
      port = ports.inference;
      openFirewallInterface = "tailscale0";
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
    persist.users.${username}.directories = [
      ".ssh"
      ".local/share/atuin"
      ".local/state/nix-flake-shortcuts"
    ];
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
