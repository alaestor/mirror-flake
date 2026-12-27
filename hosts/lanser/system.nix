{ inputs, tailnet, lan, ports, sharedPorts, apcInferencePort, armatusInferencePort }:
{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  username = config.hostIdentity.primaryUser;
  secretPath = inputs.self.secrets.path;
  streamAuth = inputs.self.secrets.describe "stream-auth.env.age";
  vaultUnit = "${utils.escapeSystemdPath config.nas.vault.mountpoint}.mount";
  staticSites = lib.filterAttrs (_: site: site.enable) {
    "0x04" = config.serve.static-site-0x04;
    bokunopi = config.serve.static-site-bokunopi;
  };
in
{
  age = {
    identityPaths = [ config.ssh-host.hostKeyPath ];
    secrets = {
      lanser-torrenting-wireguard-config = {
        file = secretPath "vpn_P2PUSCA560.conf.age";
        mode = "0400";
      };
      lanser-headplane-cookie-secret = {
        file = secretPath "headplane_cookie-secret.age";
        mode = "0400";
      };
      lanser-stream-auth = lib.mkIf streamAuth.exists {
        file = streamAuth.file;
        mode = "0400";
      };
      lanser-dufs-auth = {
        file = secretPath "dufs-auth.env.age";
        mode = "0400";
      };
      lanser-llm-gateway-keys = {
        file = secretPath "llm-gateway-keys.json.age";
        mode = "0400";
      };
    };
  };

  # Physical access is restricted, so prefer immediate console access
  # without a password, even when no graphical desktop is enabled.
  auto-login.user = username;

  services.bootvine.enable = true;

  nixpkgs.overlays = [ inputs.self.overlays.unar-gnustep ];

  environment.systemPackages = with pkgs; [
    git
    openssh
    pinentry-tty
    btop
    iftop
    ghostty
    tmux
    home-manager
    p7zip
    unrar
    unar
    mozlz4a
    chromium
  ];

  programs.neovim = {
    enable = true;
    viAlias = true;
    vimAlias = true;
    defaultEditor = true;
  };

  users.users.${username} = {
    isNormalUser = true;
    description = username;
    # Provision a root-owned password hash before the first boot; /etc/shadow is disposable.
    hashedPasswordFile = "/persist/keys/admin-password.hash";
    extraGroups = [
      "networkmanager"
      "wheel"
    ];
  };

  ssh-host = {
    port = ports.ssh;
    allowUsers = [ username ];
    comment = "lanser-hostkey";
    initrd = {
      enable = true;
      port = ports.ssh-initrd;
    };
  };

  nas = {
    vault = {
      enable = true;
      readonly = true;
    };
    pocket.enable = true;
    services.enable = true;
  };

  telemetry = {
    alloyHttpPort = ports.alloy-http;
    metricsBackendPort = ports.node-exporter;
  };
  telemetry-server = {
    enable = true;
    grafanaPort = ports.grafana;
    grafanaBackendPort = ports.grafana-backend;
    ingressPort = sharedPorts.telemetry-ingress;
    ingressBackendPort = ports.telemetry-ingress-backend;
    lokiPort = ports.loki;
  };

  # Recurring local-state backups to the NAS. Requires Forgejo state on local
  # storage, which the encrypted-root migration established.
  lanser.backups.enable = true;

  domain.remotehost.streamAuthFile = lib.mkIf streamAuth.exists config.age.secrets.lanser-stream-auth.path;

  serve = {
    mediamtx = {
      enable = true;
      port = ports.mediamtx;
      mediaPort = ports.mediamtx-media;
      mediaAddress = lan.reservations.lanser;
      publisherNetworks = [ lan.cidr ];
    };
    caddy = {
      enable = true;
      bindAddress = lan.reservations.lanser;
      readOnlyRoots = map (site: site.root) (lib.attrValues staticSites);
    };
    cinny.enable = true;
    dufs = {
      enable = true;
      port = ports.dufs;
      authFile = config.age.secrets.lanser-dufs-auth.path;
      shares = {
        Anime = "${config.nas.vault.mountpoint}/Media/Anime";
        Movies = "${config.nas.vault.mountpoint}/Media/Movies";
        Music = "${config.nas.vault.mountpoint}/Media/Music/Library";
      };
      # TODO(ui): customize dufs css
    };
    forgejo = {
      enable = true;
      port = ports.forgejo;
      # Router forwards the advertised port to this host's sshd.
      sshPort = ports.forgejo-ssh-public;
    };
    headscale = {
      enable = true;
      adminAllowedCIDRs = [ lan.cidr ];
      cookieSecretFile = config.age.secrets.lanser-headplane-cookie-secret.path;
    };
    jellyfin = {
      enable = true;
      port = ports.jellyfin;
      libraryBuilder = {
        source = "${config.nas.vault.mountpoint}/Media";
        destination = "/srv/jellymedia";
      };
    };
    llm-gateway = {
      enable = true;
      port = ports.llm-gateway;
      keysFile = config.age.secrets.lanser-llm-gateway-keys.path;
      backends = {
        armatus = {
          url = "http://armatus.${tailnet.dnsSuffix}:${toString armatusInferencePort}";
          hostHeader = "armatus.${tailnet.dnsSuffix}";
          priority = 100;
          maxConcurrent = 1;
        };
        apc = {
          url = "http://apc.${tailnet.dnsSuffix}:${toString apcInferencePort}";
          hostHeader = "apc.${tailnet.dnsSuffix}";
          priority = 200;
          maxConcurrent = 2;
        };
      };
    };
    matrix = { enable = true; port = ports.matrix; };
    static-site-0x04.enable = true;
    static-site-bokunopi.enable = true;
    torrenting = {
      enable = true;
      downloadPath = "${config.nas.pocket.mountpoint}/qbittorrent";
      # Carry on seeding torrents at their original paths across Pocket.
      workspacePaths = [ config.nas.pocket.mountpoint ];
      webuiPort = ports.qbittorrent-web;
      torrentingPort = ports.qbittorrent-peers;
    };
  };

  # VPN-Confinement creates units for every declared namespace, even if disabled.
  vpnNamespaces.wgp2p = lib.mkIf config.serve.torrenting.enable {
    wireguardConfigFile = config.age.secrets.lanser-torrenting-wireguard-config.path;
    allowedIngress = [ lan.cidr ];
  };

  # Vault brings the sites online, not Caddy. Late mounts propagate into
  # the proxy's namespace at /srv/www while /mnt stays hidden.
  systemd.mounts = lib.mapAttrsToList (name: site: {
    what = "${config.nas.vault.mountpoint}/services-static/${name}";
    where = site.root;
    type = "none";
    options = "bind,ro,_netdev,nofail";
    wantedBy = [ vaultUnit ];
    bindsTo = [ vaultUnit ];
    after = [ vaultUnit "nas-detach.service" ];
  }) staticSites;

  systemd.services = {
    stream-auth = lib.mkIf (config.serve.mediamtx.enable && streamAuth.exists) {
      after = [ "agenix.service" ];
    };
    caddy = lib.mkIf config.serve.caddy.enable {
      restartTriggers = lib.optional streamAuth.exists (builtins.hashFile "sha256" streamAuth.file);
      serviceConfig.TemporaryFileSystem = [ "/mnt:ro" ];
    };
    headplane = lib.mkIf config.serve.headscale.enable {
      after = [ "agenix.service" ];
      restartTriggers = [ (builtins.hashFile "sha256" (secretPath "headplane_cookie-secret.age")) ];
      # The administrative UI has no reason to inspect the host's NAS shares.
      serviceConfig.TemporaryFileSystem = [ "/mnt:ro" ];
    };
    dufs = lib.mkIf config.serve.dufs.enable {
      after = [ "agenix.service" "nas-detach.service" ];
      # EnvironmentFile is loaded on start, not on credential rotation.
      restartTriggers = [ (builtins.hashFile "sha256" (secretPath "dufs-auth.env.age")) ];
    };
    llm-gateway = lib.mkIf config.serve.llm-gateway.enable {
      after = [ "agenix.service" "tailscaled.service" ];
      # LoadCredential is read at service start, not on credential rotation.
      restartTriggers = [ (builtins.hashFile "sha256" (secretPath "llm-gateway-keys.json.age")) ];
      # The gateway has no reason to inspect the host's NAS shares.
      serviceConfig.TemporaryFileSystem = [ "/mnt:ro" ];
    };
    # Hide the NAS mount tree, then expose only each workload's data. Bind at
    # the original paths so Jellyfin's local alias symlinks continue to work.
    jellyfin = lib.mkIf config.serve.jellyfin.enable {
      after = lib.optional config.serve.jellyfin.libraryBuilder.enable "nas-detach.service";
      serviceConfig = {
        TemporaryFileSystem = [ "/mnt:ro" ];
        BindReadOnlyPaths = [ config.serve.jellyfin.libraryBuilder.source ];
      };
    };
    qbittorrent = lib.mkIf config.serve.torrenting.enable {
      after = [ "nas-detach.service" ];
      serviceConfig = {
        TemporaryFileSystem = [ "/mnt:ro" ];
        BindPaths = config.serve.torrenting.workspacePaths;
      };
    };
  };

  services = {
    tailscale.port = ports.tailscale;
    prometheus.port = ports.prometheus;
    headscale.port = ports.headscale;
    headplane.settings.server.port = ports.headplane;

    # TODO(workaround): use stable Tuwunel until unstable supplies system AWS-LC; tracked in [nixpkgs#570938](https://github.com/NixOS/nixpkgs/issues/570938) #READY
    matrix-tuwunel.package =
      inputs.stable-nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}.matrix-tuwunel;

    headscale.settings = {
      dns = {
        magic_dns = true;
        base_domain = tailnet.dnsSuffix;
        override_local_dns = true;
        nameservers.global = [
          "1.1.1.1"
          "1.0.0.1"
        ];
      };
      trusted_proxies = [ "127.0.0.1/32" ];
    };
  };
}
