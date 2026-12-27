{ inputs, lan, nixCache, ports }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  username = config.hostIdentity.primaryUser;
  home = "/home/${username}";
  agents = inputs.self.lib.agents;
  vmContributions = agents.codingVmContributionsFor home;
  # noblesse offloads its builds here.
  remoteBuildUser = "nixremote";
  remoteBuildServe = pkgs.writeShellScript "nix-remote-serve" ''
    case "''${SSH_ORIGINAL_COMMAND:-}" in
      "nix-daemon --stdio")        exec ${config.nix.package}/bin/nix-daemon --stdio ;;
      "nix-store --serve --write") exec ${config.nix.package}/bin/nix-store --serve --write ;;
      "nix-store --serve")         exec ${config.nix.package}/bin/nix-store --serve ;;
      *)
        echo "disallowed command" >&2
        exit 1
        ;;
    esac
  '';
in
{
  age.identityPaths = [ config.ssh-host.hostKeyPath ];

  services.bootvine.enable = true;

  # Native Codex needs the same managed hooks as the guest. User-level hooks
  # require writable trust state, which the Home Manager config cannot provide.
  environment.etc."codex/config.toml".source = agents.codexHookConfig pkgs;

  # Standalone Home Manager isn't evaluated during nixos-rebuild, so this host
  # declares the agent VM's harness state and managed Codex hooks explicitly.
  agent-vm = {
    enable = true;
    sshHostPort = ports.agent-vm-ssh;
    projectMounts = [
      config.nas.cauldron.mountpoint
      "/mnt/veracrypt1"
      "/mnt/veracrypt2"
    ];
    projectRoots = agents.sandboxWritableRootsFor home;
    inherit (vmContributions) stateDirs localStateDirs guestEnvironment;
    # Guest runs no Home Manager; place managed Codex hooks in guest /etc.
    guestEtc."codex/config.toml" = agents.codexHookConfig pkgs;
    # Authorize apc's client key for `agent-vm-session` SSH logins.
    authorizedKeys = [ inputs.self.data.vars.sshClientPublicKeys.apc ];
    # Outlive short gaps between sessions; `agent-vm-stop` tears down on demand.
    lifecycle.lingerSeconds = 10 * 60;
  };

  # Keep wrapper admission in sync even for the standalone home.
  userEnvironment.sharedModules = [
    (hm: lib.mkIf (hm.config.userEnvironment.username == username) {
      agents.projectMounts = config.agent-vm.projectMounts;
    })
  ];

  serve.nix-cache = {
    enable = true;
    inherit (nixCache) authority port rotation;
    backendPort = ports.nix-cache-backend;
    privateInterface = "tailscale0";
  };

  services.tailscale.port = ports.tailscale;
  telemetry = {
    alloyHttpPort = ports.alloy-http;
    metricsBackendPort = ports.node-exporter;
  };

  ssh-host.port = ports.ssh;
  ssh-host.authorizedKeys = [
    inputs.self.data.vars.sshClientPublicKeys.noblesse
  ];

  nixpkgs.overlays = [ inputs.self.overlays.unar-gnustep ];

  environment = {
    sessionVariables.NIXOS_OZONE_WL = "1";
    systemPackages = with pkgs; [
      pinentry-tty
      wl-clipboard-rs
      xkill
      nfs-utils
      p7zip
      unrar
      unar
      lzip
      mozlz4a
      kdePackages.kgpg
      #kdePackages.ksystemlog
      kdePackages.partitionmanager
      kdePackages.xdg-desktop-portal-kde
    ];
  };

  fonts.packages = builtins.filter lib.attrsets.isDerivation (builtins.attrValues pkgs.nerd-fonts);

  # Host-specific Nix settings only; baseline defaults live in global-config.nix.
  nix.settings = {
    allowed-users = [
      "@wheel"
      # Agent VM daemon proxy; intentionally allowed but not trusted.
      config.agent-vm.nixProxyUser
      # Trusted does not imply allowed.
      remoteBuildUser
    ];
    # WARN(SECURITY): Noblesse is intentionally root-trusted on APC through this account; offloading input-addressed derivations requires daemon trust (store-poisoning = root-equivalent), so it is isolated from `user`. The forced SSH command does not remove this trust relationship.
    trusted-users = [ remoteBuildUser ];
  };

  # Dedicated forced-command account for noblesse builds; kept off
  # `ssh-host.authorizedKeys` so administrative keys cannot reach it.
  users.users.${remoteBuildUser} = {
    isSystemUser = true;
    group = remoteBuildUser;
    home = "/var/empty";
    # sshd runs the forced command through the login shell, so not nologin.
    shell = pkgs.bashInteractive;
    description = "Trusted remote-build account for noblesse";
    openssh.authorizedKeys.keys = [
      "command=\"${remoteBuildServe}\",restrict ${inputs.self.data.vars.sshClientPublicKeys.noblesse}"
    ];
  };
  users.groups.${remoteBuildUser} = { };

  # Merges with ssh-host.allowUsers without attaching administrative keys.
  services.openssh.settings.AllowUsers = [ remoteBuildUser ];

  nas = {
    server = lan.nas;
    cauldron.enable = true;
    vault.enable = true;
    pocket.enable = true;
  };

  # NFSv4.2 client only; no local portmapper needed.
  services.rpcbind.enable = lib.mkForce false;

  programs.virt-manager.enable = true;

  # Volatile scratch space for downloads (cap, not reserved RAM).
  fileSystems."${home}/tmp" = {
    device = "tmpfs";
    fsType = "tmpfs";
    options = [
      "size=4G"
      "noswap"
      "nodev"
      "nosuid"
      "mode=0700"
      "uid=${toString config.users.users.${username}.uid}"
    ];
  };

  steam-gaming = {
    enable = true;
    remotePlay.openFirewall = true;
    suppressCrashReports = true;
  };

  # Overrides baseline server-hardening.
  security.lockKernelModules = false;

  services.ratbagd = {
    enable = true;
    package = pkgs.libratbag;
  };

  users.users.${username} = {
    isNormalUser = true;
    # The guest mirrors this identity and stops with this fixed user manager.
    uid = 1000;
    description = username;
    extraGroups = [
      "networkmanager"
      "wheel"
      "kvm"
      "ydotool"
      "uinput"
    ];
  };

  virtualisation = {
    libvirtd.enable = true;
    podman = {
      enable = true;
      dockerCompat = true;
    };
  };

  xdg.portal.enable = true;

  # KDE surfaces desktop notifications for earlyoom.
  memory-manager.earlyoom.notifications = true;

}
