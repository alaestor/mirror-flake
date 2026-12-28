{
  inputs,
  pkgs,
  system,
  ...
}:
let
  lib = inputs.nixpkgs.lib;
  harness = import ./lib/serve-contract.nix { inherit inputs system; };
  nixos = inputs.self.modules.nixos;
  inherit (import ./lib/cache-fixture.nix { inherit inputs pkgs system; }) cacheModule cache;
  cacheWithoutKey = cache { serve.nix-cache.rotation = 2; };
  cacheSignerOverride = cache { nix-store-signing.rotation = 2; };
  cacheWithKey = cache { };

  forgejoWithNas = harness.evaluate [
    nixos.serve-forgejo
    nixos.nas
    nixos.user-environment
    {
      nas.services.mountpoint = "/mnt/fixture-nas";
      serve.forgejo = { enable = true; domain = "git.example.test"; };
    }
  ];
  forgejoCustomRoot = harness.evaluate [
    nixos.serve-forgejo
    {
      serve.forgejo = {
        enable = true;
        domain = "git.example.test";
        dataRoot = "/srv/fixture-forgejo";
      };
    }
  ];

  vpnPolicy = {
    wireguardConfigFile = "/run/fixture.conf";
    allowedIngress = [ "192.0.2.0/24" ];
  };
  vpnHost.vpnNamespaces.wgp2p = vpnPolicy;
  sharedVpn = overrides: harness.evaluate [
    nixos.serve-torrenting
    nixos.serve-bitmagnet
    vpnHost
    {
      serve.torrenting.enable = true;
      serve.bitmagnet.enable = true;
    }
    overrides
  ];
  checkVpn = name: units: webPorts: peerPorts: config:
    let
      ns = config.vpnNamespaces.${name};
      confined = unit:
        config.systemd.services.${unit}.serviceConfig.NetworkNamespacePath == "/run/netns/${name}";
      sorted = lib.sort builtins.lessThan;
    in {
      assertion = ns.enable && ns.wireguardConfigFile == vpnPolicy.wireguardConfigFile
        && ns.allowedIngress == vpnPolicy.allowedIngress
        && builtins.all confined units
        && sorted (map (p: p.from) ns.portMappings) == sorted webPorts
        && builtins.all (p: p.from == p.to) ns.portMappings
        && sorted ns.vpn.allowedTCPPorts == sorted peerPorts
        && sorted ns.vpn.allowedUDPPorts == sorted peerPorts;
      message = "VPN policy, confinement or port contributions changed for ${lib.concatStringsSep ", " units}";
    };

  storageDefaults = extra:
    let
      config = harness.evaluate ([
        nixos.serve-filebrowser
        nixos.serve-jellyfin
        nixos.serve-torrenting
        vpnHost
        nixos.serve-static-site-0x04
        nixos.serve-static-site-bokunopi
        {
          serve.jellyfin.enable = true;
          serve.torrenting.enable = true;
        }
      ] ++ extra);
    in {
      inherit (config.serve.filebrowser) root;
      inherit (config.serve.torrenting) downloadPath;
      media = config.serve.jellyfin.libraryBuilder.source;
      site = config.serve.static-site-0x04.root;
      otherSite = config.serve.static-site-bokunopi.root;
      detachOrdered = lib.any (unit:
        lib.elem "nas-detach.service" config.systemd.services.${unit}.after
      ) [ "jellyfin" "qbittorrent" ];
    };
  storageWithNas = storageDefaults [
    nixos.nas
    nixos.user-environment
    {
      nas.vault.mountpoint = "/mnt/fixture-vault";
      nas.pocket.mountpoint = "/mnt/fixture-pocket";
    }
  ];

  jellyfinWithIdentity = harness.evaluate [
    nixos.serve-jellyfin
    ({ lib, ... }: {
      options.hostIdentity = lib.mkOption { type = lib.types.attrs; };
      config = {
        hostIdentity.primaryUser = "fixture-admin";
        serve.jellyfin.enable = true;
      };
    })
  ];
  jellyfinCustomUser = harness.evaluate [
    nixos.serve-jellyfin
    {
      serve.jellyfin = {
        enable = true;
        user = "fixture-media";
        libraryBuilder.enable = false;
      };
      systemd.services.jellyfin.serviceConfig.ProtectHome = false;
      serviceHardening.units.jellyfin.exceptions.ProtectHome = "This fixture permits a home-directory library.";
    }
  ];
  jellyfinWeakened = harness.evaluate [
    nixos.serve-jellyfin
    ({ lib, ... }: {
      serve.jellyfin.enable = true;
      systemd.services.jellyfin.serviceConfig = {
        NoNewPrivileges = lib.mkForce false;
        CapabilityBoundingSet = lib.mkForce [ ];
      };
    })
  ];
  missingHardenedUnit = harness.evaluate [
    nixos.service-hardening
    { serviceHardening.units.fixture-missing = { }; }
  ];

  filebrowserCustomPaths = harness.evaluate [
    nixos.serve-filebrowser
    {
      serve.filebrowser = { enable = true; root = "/srv/fixture-media"; };
      services.filebrowser.settings.database = "/srv/fixture-filebrowser/database.db";
    }
  ];
  jellyfinCustomPaths = harness.evaluate [
    nixos.serve-jellyfin
    {
      serve.jellyfin = {
        enable = true;
        libraryBuilder.source = "/srv/fixture-media";
      };
      services.jellyfin = {
        dataDir = "/srv/fixture-jellyfin/data";
        configDir = "/srv/fixture-jellyfin/config";
        cacheDir = "/srv/fixture-jellyfin/cache";
        logDir = "/srv/fixture-jellyfin/log";
        hardwareAcceleration = { enable = true; device = "/dev/dri/renderD129"; };
      };
    }
  ];
  torrentingCustomPaths = harness.evaluate [
    nixos.serve-torrenting
    vpnHost
    {
      serve.torrenting = {
        enable = true;
        downloadPath = "/srv/fixture-downloads";
        workspacePaths = [ "/srv/fixture-workspace" ];
      };
      services.qbittorrent.profileDir = "/srv/fixture-qbittorrent";
    }
  ];
  torrentingNestedDownload = harness.evaluate [
    nixos.serve-torrenting
    vpnHost
    {
      serve.torrenting = {
        enable = true;
        downloadPath = "/srv/fixture-workspace/downloads";
        workspacePaths = [ "/srv/fixture-workspace" ];
      };
      services.qbittorrent.profileDir = "/srv/fixture-qbittorrent";
    }
  ];

  caddyTlsCurves = enabled: harness.evaluate [
    nixos.serve-caddy
    {
      serve.caddy.enable = enabled;
      services.caddy.virtualHosts = {
        "https.example".extraConfig = "respond ok";
        "http://plain.example".extraConfig = "respond ok";
      };
    }
  ];
  caddyTlsCurvesEnabled = caddyTlsCurves true;
  caddyTlsCurvesDisabled = caddyTlsCurves false;

  # A service whose data root can sit on a network share must order itself
  # against that mount, or shutdown tries to unmount the share out from under
  # a service still holding files open on it.
  mountOrdering =
    unit: getPath: config: {
      assertion = lib.elem (getPath config) (
        lib.attrByPath [ "systemd" "services" unit "unitConfig" "RequiresMountsFor" ] [ ] config
      );
      message = "${unit} does not require the mount holding its data root";
    };

  daemonCases = [
    {
      name = "bitmagnet";
      module = {
        imports = [ nixos.serve-bitmagnet ];
        vpnNamespaces.fixture = vpnPolicy;
      };
      hardenedUnits = [ "bitmagnet" ];
      activationPaths = [
        [ "services" "bitmagnet" "enable" ]
        [ "services" "postgresql" "enable" ]
        [ "security" "apparmor" "enable" ]
      ];
      enabledConfig.namespace = "fixture";
      enabledAssertions = [
        (checkVpn "fixture" [ "bitmagnet" ] [ 3333 ] [ 3334 ])
        (config: {
          assertion = config.vpnNamespaces.fixture.allowedEgress == [ ]
            && config.services.postgresql.settings.listen_addresses == "localhost"
            && !(lib.elem "fixture.service" config.systemd.services.postgresql.after);
          message = "Bitmagnet must not require VPN egress, a database listener or bridge ordering";
        })
      ];
    }
    {
      name = "caddy";
      hardenedUnits = [ "caddy" ];
      module = nixos.serve-caddy;
      activationPaths = [ [ "services" "caddy" "enable" ] [ "security" "apparmor" "enable" ] ];
      enabledAssertions = [ (config: {
        assertion =
          config.systemd.services.caddy.serviceConfig.AppArmorProfile == "serve-caddy"
          && config.security.apparmor.policies.serve-caddy.state == "enforce"
          && config.systemd.services.caddy.unitConfig.AssertSecurity == "apparmor"
          && builtins.elem "apparmor.service" config.systemd.services.caddy.requires;
        message = "Caddy must fail closed when its AppArmor profile is unavailable";
      }) (config: {
        assertion = with config.systemd.services.caddy.serviceConfig;
          ProtectSystem == "strict" && lib.elem "/run" ReadOnlyPaths
          && lib.elem config.services.caddy.dataDir ReadWritePaths
          && lib.elem config.services.caddy.logDir ReadWritePaths
          && lib.elem "/run/caddy" ReadWritePaths
          && RuntimeDirectory == [ "caddy" ] && RuntimeDirectoryMode == "0700"
          && AmbientCapabilities == [ "" "CAP_NET_BIND_SERVICE" ]
          && CapabilityBoundingSet == [ "CAP_NET_BIND_SERVICE" ];
        message = "Caddy must restrict filesystem writes and retain only low-port binding capability";
      }) (config: {
        assertion =
          config.serve.caddy.tlsCurves == [ "x25519mlkem768" "x25519" "secp384r1" ]
          && !(builtins.elem "secp256r1" config.serve.caddy.tlsCurves)
          && lib.hasInfix "key_type p384" config.services.caddy.globalConfig;
        message = "Caddy must prefer X25519MLKEM768, exclude P-256 curves, and use P-384 ACME keys";
      }) ];
    }
    {
      name = "dufs";
      hardenedUnits = [ "dufs" ];
      module = nixos.serve-dufs;
      activationPaths = [ [ "services" "dufs" "enable" ] [ "security" "apparmor" "enable" ] ];
      enabledConfig = {
        authFile = "/run/secrets/fixture-dufs.env";
        shares = { Films = "/srv/fixture-films"; Audio = "/srv/fixture-audio"; };
      };
      enabledAssertions = [
        (mountOrdering "dufs" (_: "/srv/fixture-films"))
        (mountOrdering "dufs" (_: "/srv/fixture-audio"))
        (config: {
          assertion = with config.systemd.services.dufs.serviceConfig;
            RootDirectory == "/run/dufs-root"
            && ProtectSystem == "strict" && ProtectHome && PrivateTmp
            && ReadWritePaths == [ ] && ReadOnlyPaths == [ "+/run" ]
            && BindReadOnlyPaths == [ builtins.storeDir "/srv/fixture-audio:/media/Audio" "/srv/fixture-films:/media/Films" ]
            && EnvironmentFile == [ "/run/secrets/fixture-dufs.env" ]
            && AppArmorProfile == "serve-dufs"
            && config.security.apparmor.enable
            && config.security.apparmor.policies.serve-dufs.state == "enforce"
            && config.systemd.services.dufs.unitConfig.AssertSecurity == "apparmor"
            && builtins.elem "apparmor.service" config.systemd.services.dufs.requires
            && builtins.elem "apparmor.service" config.systemd.services.dufs.after
            && config.services.dufs.bindAddresses == [ "127.0.0.1" ]
            && config.services.dufs.settings.allow-search
            && config.services.dufs.settings.allow-archive
            && !config.services.dufs.settings.allow-upload
            && !config.services.dufs.settings.allow-delete;
          message = "Dufs must expose only selected read-only shares, require runtime accounts, and keep its listener private";
        })
      ];
    }
    {
      name = "filebrowser";
      hardenedUnits = [ "filebrowser" ];
      module = nixos.serve-filebrowser;
      activationPaths = [ [ "services" "filebrowser" "enable" ] ];
      enabledAssertions = [
        (mountOrdering "filebrowser" (config: config.serve.filebrowser.root))
        (config: {
          assertion = with config.systemd.services.filebrowser.serviceConfig;
            ProtectSystem == "strict" && ProtectHome && PrivateTmp
            && lib.elem "/run" ReadOnlyPaths && lib.elem config.serve.filebrowser.root ReadOnlyPaths
            && !(lib.elem config.serve.filebrowser.root ReadWritePaths);
          message = "Filebrowser must protect the host filesystem and keep media read-only";
        })
      ];
    }
    {
      name = "forgejo";
      hardenedUnits = [ "forgejo" ];
      module = nixos.serve-forgejo;
      activationPaths = [ [ "services" "forgejo" "enable" ] [ "security" "apparmor" "enable" ] ];
      enabledConfig.domain = "git.example.test";
      enabledAssertions = [
        (config: {
          assertion = config.systemd.services.forgejo.serviceConfig.AppArmorProfile == "serve-forgejo"
            && config.security.apparmor.policies.serve-forgejo.state == "enforce"
            && config.security.apparmor.policies.serve-forgejo-ssh.state == "enforce"
            && config.systemd.services.forgejo.unitConfig.AssertSecurity == "apparmor"
            && builtins.elem "apparmor.service" config.systemd.services.forgejo.requires;
          message = "Forgejo must fail closed when its AppArmor profile is unavailable";
        })
        (mountOrdering "forgejo" (config: config.serve.forgejo.dataRoot))
        (mountOrdering "forgejo-secrets" (config: config.serve.forgejo.dataRoot))
        (config: {
          assertion = config.serve.forgejo.dataRoot == "/var/lib/forgejo"
            && config.services.forgejo.stateDir == "/var/lib/forgejo/state"
            && config.services.forgejo.lfs.contentDir == "/var/lib/forgejo/lfs";
          message = "Forgejo does not default to local state and LFS storage";
        })
        (config: {
          assertion = !(config.environment.etc ? "ssh/authorized_keys_command_forgejo")
            && !(lib.hasInfix "AuthorizedKeysCommand" config.services.openssh.extraConfig)
            && builtins.all (unit: !(lib.elem "nas-detach.service" config.systemd.services.${unit}.after))
              [ "forgejo" "forgejo-secrets" ];
          message = "Forgejo installs host-specific NAS or SSH workarounds";
        })
      ];
    }
    {
      name = "headscale";
      hardenedUnits = [ "headplane" "headscale" ];
      module = nixos.serve-headscale;
      activationPaths = [
        [ "services" "headscale" "enable" ]
        [ "services" "headplane" "enable" ]
        [ "security" "apparmor" "enable" ]
      ];
      enabledAssertions = [
        (config: {
          assertion =
            config.systemd.services.headscale.serviceConfig.AppArmorProfile == "serve-headscale"
            && config.security.apparmor.policies.serve-headscale.state == "enforce"
            && config.systemd.services.headscale.unitConfig.AssertSecurity == "apparmor"
            && builtins.elem "apparmor.service" config.systemd.services.headscale.requires;
          message = "Headscale must fail closed when its AppArmor profile is unavailable";
        })
        (config: {
          assertion =
            config.systemd.services.headplane.serviceConfig.AppArmorProfile == "serve-headplane"
            && config.security.apparmor.policies.serve-headplane.state == "enforce"
            && config.systemd.services.headplane.unitConfig.AssertSecurity == "apparmor"
            && builtins.elem "apparmor.service" config.systemd.services.headplane.requires;
          message = "Headplane must fail closed when its AppArmor profile is unavailable";
        })
        (config: {
          assertion = with config.systemd.services.headplane.serviceConfig;
            User == "headplane" && Group == "headplane"
            && User != config.services.headscale.user
            && ProtectSystem == "strict" && ProtectHome && PrivateTmp
            && lib.elem "/run" ReadOnlyPaths
            && lib.elem "/var/lib/headscale" InaccessiblePaths
            && !config.services.headplane.settings.integration.proc.enabled;
          message = "Headplane must isolate its account and filesystem without Headscale process control";
        })
      ];
    }
    {
      name = "jellyfin";
      hardenedUnits = [ "jellyfin" ];
      module = nixos.serve-jellyfin;
      activationPaths = [ [ "services" "jellyfin" "enable" ] ];
      enabledAssertions = [
        (mountOrdering "jellyfin" (config: config.serve.jellyfin.libraryBuilder.source))
        (config: {
          assertion = with config.systemd.services.jellyfin.serviceConfig;
            ProtectSystem == "strict" && DevicePolicy == "closed"
            && lib.elem "/run" ReadOnlyPaths && lib.elem config.serve.jellyfin.libraryBuilder.source ReadOnlyPaths
            && !(lib.elem config.serve.jellyfin.libraryBuilder.source ReadWritePaths);
          message = "Jellyfin must protect the host filesystem, keep media read-only, and restrict devices";
        })
      ];
    }
    {
      name = "llm-gateway";
      hardenedUnits = [ "llm-gateway" ];
      module = nixos.serve-llm-gateway;
      activationPaths = [
        [ "systemd" "services" "llm-gateway" "enable" ]
        [ "security" "apparmor" "enable" ]
      ];
      enabledConfig = {
        keysFile = "/run/secrets/fixture-llm-gateway-keys.json";
        backends.fixture = {
          url = "http://127.0.0.1:18080";
          hostHeader = "fixture.tailnet.example";
          priority = 100;
          maxConcurrent = 2;
        };
      };
      enabledAssertions = [
        (config: {
          assertion = with config.systemd.services.llm-gateway.serviceConfig;
            User == "llm-gateway"
            && Group == "llm-gateway"
            && MemoryHigh == "1G"
            && MemoryMax == "1536M"
            && ProtectSystem == "strict"
            && ProtectHome
            && PrivateTmp
            && PrivateDevices
            && ReadOnlyPaths == [ "/run" ]
            && LoadCredential == [ "keys:/run/secrets/fixture-llm-gateway-keys.json" ]
            && AppArmorProfile == "serve-llm-gateway"
            && config.security.apparmor.enable
            && config.security.apparmor.policies.serve-llm-gateway.state == "enforce"
            && config.systemd.services.llm-gateway.unitConfig.AssertSecurity == "apparmor"
            && builtins.elem "apparmor.service" config.systemd.services.llm-gateway.requires
            && builtins.elem "apparmor.service" config.systemd.services.llm-gateway.after
            && config.serve.llm-gateway.address == "127.0.0.1";
          message = "llm-gateway must run confined, require runtime keys via LoadCredential, and bind loopback by default";
        })
      ];
    }
    {
      name = "stream";
      hardenedUnits = [ "stream" ];
      module = nixos.serve-stream;
      activationPaths = [
        [ "systemd" "services" "stream" "enable" ]
        [ "webrtcSender" "enable" ]
      ];
      enabledConfig = streamConfig;
      enabledAssertions = [ (config: {
        assertion = with config.systemd.services.stream.serviceConfig;
          LoadCredential == "keys:/run/secrets/stream.json"
          && lib.hasInfix "-listen 127.0.0.1:18889" ExecStart
          && KillMode == "control-group";
        message = "Stream must bind loopback and couple credential and relay lifetimes";
      }) ];
    }
    {
      name = "matrix";
      hardenedUnits = [ "tuwunel" ];
      module = nixos.serve-matrix;
      activationPaths = [ [ "services" "matrix-tuwunel" "enable" ] ];
      enabledConfig.serverName = "example.test";
      enabledAssertions = [ (config: {
        assertion = config.security.apparmor.enable
          && config.systemd.services.tuwunel.serviceConfig.AppArmorProfile == "serve-tuwunel"
          && config.systemd.services.tuwunel.unitConfig.AssertSecurity == "apparmor"
          && lib.elem "apparmor.service" config.systemd.services.tuwunel.requires;
        message = "Tuwunel must fail closed when its AppArmor profile is unavailable";
      }) ];
    }
    {
      name = "nix-cache";
      hardenedUnits = [ "nix-cache-proxy" "nix-serve" ];
      module = cacheModule;
      activationPaths = [ [ "services" "nix-serve" "enable" ] ];
      enabledConfig.authority = "cache.example.test";
      enabledAssertions = [ (config: {
        assertion = config.services.nix-serve.bindAddress == "127.0.0.1"
          && config.services.nix-serve.port == config.serve.nix-cache.backendPort
          && config.systemd.sockets.nix-cache-proxy.socketConfig.BindToDevice == config.serve.nix-cache.privateInterface
          && config.networking.firewall.interfaces == { };
        message = "cache must use a device-bound socket for its loopback backend and leave firewall policy to the host";
      }) ];
    }
    {
      name = "torrenting";
      hardenedUnits = [ "qbittorrent" ];
      module.imports = [ nixos.serve-torrenting vpnHost ];
      activationPaths = [ [ "services" "qbittorrent" "enable" ] [ "security" "apparmor" "enable" ] ];
      enabledAssertions = [
        (mountOrdering "qbittorrent" (config: config.serve.torrenting.downloadPath))
        (checkVpn "wgp2p" [ "qbittorrent" ] [ 58080 ] [ 16868 ])
        (config: {
          assertion =
            config.systemd.services.qbittorrent.serviceConfig.AppArmorProfile == "serve-qbittorrent"
            && config.security.apparmor.policies.serve-qbittorrent.state == "enforce"
            && config.systemd.services.qbittorrent.unitConfig.AssertSecurity == "apparmor"
            && builtins.elem "apparmor.service" config.systemd.services.qbittorrent.requires;
          message = "qBittorrent must fail closed when its AppArmor profile is unavailable";
        })
        (config: {
          assertion = with config.systemd.services.qbittorrent.serviceConfig;
            ProtectSystem == "strict" && PrivateTmp && lib.elem "/run" ReadOnlyPaths
            && ReadWritePaths == [ config.services.qbittorrent.profileDir ]
            && lib.elem "${config.serve.torrenting.namespace}-tunnel.service" config.systemd.services.qbittorrent.after
            && builtins.any (lib.hasInfix "/qBittorrent/config/lockfile") ExecStartPre;
          message = "qBittorrent must restrict writes, clear stale lockfiles, and order after the VPN tunnel";
        })
      ];
    }
  ];

  # Static sites contribute content roots, not units. Their public routes
  # are exercised separately by the domain assertions below.
  staticSite = name: {
    inherit name;
    module = nixos."serve-${name}";
    enabledConfig.root = "/srv/site-fixture";
    enabledAssertions = [ (config: {
      assertion = config.serve.${name}.root == "/srv/site-fixture";
      message = "serve-${name} ignored the configured content root";
    }) ];
  };
  artifactCases = [
    (staticSite "static-site-0x04")
    (staticSite "static-site-bokunopi")
    {
      name = "cinny";
      module = nixos.serve-cinny;
      enabledConfig.homeserver = "restricted.example.test";
      enabledAssertions = [ (config: {
        assertion = lib.isDerivation config.serve.cinny.package;
        message = "serve-cinny must produce a client package";
      }) ];
    }
  ];
  cases = daemonCases ++ map (artifact: artifact // {
    activationPaths = [ ];
    hardenedUnits = [ ];
  }) artifactCases;
  exports = builtins.filter (lib.hasPrefix "serve-") (builtins.attrNames nixos);
  covered = map (case: "serve-${case.name}") cases;

  serviceAssertions = lib.concatMap harness.serviceCase cases ++ [
    (checkVpn "wgp2p" [ "qbittorrent" "bitmagnet" ] [ 58080 3333 ] [ 16868 3334 ] (sharedVpn { }))
    (let
      disabled = sharedVpn { vpnNamespaces.wgp2p.enable = false; };
      errors = map (a: a.message) (builtins.filter (a: !a.assertion) disabled.assertions);
    in {
      assertion = builtins.all (name:
        lib.elem "serve.${name} requires vpnNamespaces.wgp2p.enable" errors
      ) [ "torrenting" "bitmagnet" ];
      message = "Both services must reject an explicitly disabled VPN namespace";
    })
  ];

  domainDisabled = harness.evaluate [
    nixos.domain-0x04
    {
      serve.matrix.serverName = lib.mkDefault "other.test";
      serve.cinny.homeserver = lib.mkDefault "other.test";
      serve.forgejo.domain = lib.mkDefault "git.other.test";
    }
  ];
  domainStatic = harness.evaluate [
    nixos.domain-0x04
    { serve.static-site-0x04 = { enable = true; root = "/srv/site-fixture"; }; }
  ];
  domainHeadscale = harness.evaluate [
    nixos.domain-0x04
    { serve.headscale.enable = true; }
  ];
  domainMatrix = harness.evaluate [
    nixos.domain-0x04
    { serve.matrix.enable = true; }
  ];
  domainLlmGateway = harness.evaluate [
    nixos.domain-0x04
    {
      serve.llm-gateway = {
        enable = true;
        keysFile = "/run/secrets/fixture-llm-gateway-keys.json";
        backends.fixture.url = "http://127.0.0.1:18080";
      };
    }
  ];

  bokunopiDisabled = harness.evaluate [ nixos.domain-bokunopi ];
  bokunopiEnabled = harness.evaluate [
    nixos.domain-bokunopi
    { serve.static-site-bokunopi = { enable = true; root = "/srv/other-site-fixture"; }; }
  ];

  streamConfig = {
    port = 18889;
    mediaPort = 18189;
    keysFile = "/run/secrets/stream.json";
    apiPort = 19997;
    signalingPort = 18890;
  };
  streamOnly = harness.evaluate [
    nixos.domain-remotehost
    { serve.stream = streamConfig // { enable = true; }; }
  ];
  streamWithJellyfin = harness.evaluate [
    nixos.domain-remotehost
    {
      serve.stream = streamConfig // { enable = true; };
      serve.jellyfin.enable = true;
    }
  ];
  remotehostDisabled = harness.evaluate [ nixos.domain-remotehost ];
  remotehostEnabled = harness.evaluate [
    nixos.domain-remotehost
    {
      serve.dufs = {
        enable = true;
        authFile = "/run/secrets/fixture-dufs.env";
        shares.Films = "/srv/fixture-films";
      };
      serve.jellyfin.enable = true;
    }
  ];

  domainAssertions = [
    {
      assertion = harness.hardeningFailures jellyfinWeakened == [
        "serviceHardening: jellyfin.service fails sandbox checks: CapabilityBoundingSet, NoNewPrivileges"
      ];
      message = "Hardening must reject an empty list that emits no capability directive and an explicitly disabled privilege guard";
    }
    {
      assertion = harness.hardeningFailures missingHardenedUnit == [
        "serviceHardening: fixture-missing.service is enrolled but missing or disabled"
      ];
      message = "Hardening must catch a unit that was renamed or removed";
    }
    {
      assertion = with filebrowserCustomPaths.systemd.services.filebrowser.serviceConfig;
        ReadWritePaths == [ "/srv/fixture-filebrowser" ]
        && ReadOnlyPaths == [ "/run" "/srv/fixture-media" ]
        && StateDirectory == "filebrowser" && CacheDirectory == "filebrowser";
      message = "Filebrowser must derive write exceptions from its database and preserve managed state/cache directories";
    }
    {
      assertion = with jellyfinCustomPaths.systemd.services.jellyfin.serviceConfig;
        ReadWritePaths == [
          "/srv/fixture-jellyfin/data" "/srv/fixture-jellyfin/config"
          "/srv/fixture-jellyfin/cache" "/srv/fixture-jellyfin/log"
        ]
        && ReadOnlyPaths == [ "/run" "/srv/fixture-media" ]
        && DevicePolicy == "closed" && lib.elem "/dev/dri/renderD129 rw" DeviceAllow;
      message = "Jellyfin must follow custom application paths and retain explicitly allowed acceleration devices";
    }
    {
      assertion =
        let unit = torrentingCustomPaths.systemd.services.qbittorrent;
        in unit.serviceConfig.ReadWritePaths == [
          "/srv/fixture-qbittorrent" "/srv/fixture-downloads" "/srv/fixture-workspace"
        ] && lib.elem "/srv/fixture-workspace" unit.unitConfig.RequiresMountsFor;
      message = "qBittorrent must follow custom profile, download, and workspace paths";
    }
    {
      assertion =
        let unit = torrentingNestedDownload.systemd.services.qbittorrent;
        in unit.serviceConfig.ReadWritePaths == [
          "/srv/fixture-qbittorrent" "/srv/fixture-workspace"
        ] && lib.elem "/srv/fixture-workspace/downloads" unit.unitConfig.RequiresMountsFor;
      message = "qBittorrent must not create nested ReadWritePaths bind mounts under a workspace path";
    }
    {
      assertion = storageWithNas == storageDefaults [ ] && !storageWithNas.detachOrdered;
      message = "reusable storage defaults and ordering must not depend on NAS configuration";
    }
    {
      assertion = jellyfinWithIdentity.services.jellyfin.user == "jellyfin"
        && jellyfinWithIdentity.users.users.jellyfin.isSystemUser
        && jellyfinWithIdentity.systemd.services.jellyfin.serviceConfig.ProtectHome;
      message = "Jellyfin must use its dedicated account and hide home directories even on an identified host";
    }
    {
      assertion = jellyfinCustomUser.services.jellyfin.user == "fixture-media"
        && harness.hardeningFailures jellyfinCustomUser == [ ]
        && !jellyfinCustomUser.systemd.services.jellyfin.serviceConfig.ProtectHome
        && jellyfinCustomUser.systemd.services.jellyfin.serviceConfig.ReadOnlyPaths == [ "/run" ]
        && !(lib.elem "nas-detach.service" jellyfinCustomUser.systemd.services.jellyfin.after)
        && !(lib.elem "/mnt/Vault/Media" jellyfinCustomUser.systemd.services.jellyfin.unitConfig.RequiresMountsFor);
      message = "Jellyfin must allow explicit account/home refinements and omit library mount dependencies when disabled";
    }
    {
      assertion = forgejoWithNas.serve.forgejo.dataRoot == "/var/lib/forgejo";
      message = "Importing NAS changes Forgejo's storage placement";
    }
    {
      assertion = forgejoCustomRoot.services.forgejo.stateDir == "/srv/fixture-forgejo/state"
        && forgejoCustomRoot.services.forgejo.lfs.contentDir == "/srv/fixture-forgejo/lfs"
        && builtins.all (unit:
          lib.elem "/srv/fixture-forgejo" forgejoCustomRoot.systemd.services.${unit}.unitConfig.RequiresMountsFor
        ) [ "forgejo" "forgejo-secrets" ];
      message = "Forgejo ignores the configured data root for state, LFS, or mount dependencies";
    }
    {
      assertion = cacheWithKey.age.secrets.nix-store-signing-key.path
        == cacheWithKey.services.nix-serve.secretKeyFile;
      message = "cache must use the signing key deployed by Agenix";
    }
    {
      assertion = builtins.all (cfg:
        !cfg.services.nix-serve.enable
        && !(cfg.age.secrets ? nix-store-signing-key)
        && cfg.serviceHardening.units == { }
        && !(cfg.systemd.sockets ? nix-cache-proxy)
        && builtins.any (lib.hasInfix "nix-serve was not enabled") cfg.warnings
      ) [ cacheWithoutKey cacheSignerOverride ];
      message = "cache without a signing key must stay closed and warn rather than serve unsigned paths";
    }
    {
      assertion = with domainDisabled.serve;
        matrix.serverName == "other.test"
        && cinny.homeserver == "other.test"
        && forgejo.domain == "git.other.test"
        && llm-gateway.domain == null;
      message = "domain-0x04 assigns public names to disabled services";
    }
    {
      assertion = domainDisabled.services.caddy.virtualHosts == { };
      message = "domain-0x04 creates routes with all members disabled";
    }
    {
      assertion = domainDisabled.networking.firewall.allowedTCPPorts == [ ];
      message = "domain-0x04 opens public ingress with all members disabled";
    }
    {
      assertion = builtins.attrNames domainStatic.services.caddy.virtualHosts == [ "0x04.cc" ]
        && lib.hasInfix "root * /srv/site-fixture" domainStatic.services.caddy.virtualHosts."0x04.cc".extraConfig
        && domainStatic.networking.firewall.allowedTCPPorts == [ 80 443 ];
      message = "domain-0x04 did not expose only the configured static content root";
    }
    {
      assertion = builtins.attrNames domainHeadscale.services.caddy.virtualHosts == [ "headscale.0x04.cc" ];
      message = "domain-0x04 did not create only the Headscale route";
    }
    {
      assertion = domainHeadscale.networking.firewall.allowedTCPPorts == [ 80 443 ];
      message = "domain-0x04 Headscale ingress differs from ports 80 and 443";
    }
    {
      assertion = domainHeadscale.services.headscale.settings.server_url == "https://headscale.0x04.cc"
        && (domainHeadscale.services.headplane.settings.server.base_url or null) == "https://headscale.0x04.cc"
        && (domainHeadscale.services.headplane.settings.headscale.public_url or null) == "https://headscale.0x04.cc";
      message = "domain-0x04 did not configure the public URLs for Headscale and Headplane";
    }
    {
      assertion = (domainDisabled.services.headscale.settings.server_url or null) != "https://headscale.0x04.cc"
        && (domainDisabled.services.headplane.settings.server.base_url or null) != "https://headscale.0x04.cc"
        && (domainDisabled.services.headplane.settings.headscale.public_url or null) != "https://headscale.0x04.cc";
      message = "domain-0x04 configures Headscale public URLs while the service is disabled";
    }
    {
      assertion = domainMatrix.services.matrix-tuwunel.enable;
      message = "domain-0x04 did not configure Matrix when enabled";
    }
    {
      assertion = domainMatrix.networking.firewall.allowedTCPPorts == [ 80 443 8448 ];
      message = "domain-0x04 Matrix ingress differs from ports 80, 443, and 8448";
    }
    {
      assertion = builtins.attrNames domainLlmGateway.services.caddy.virtualHosts == [ "llm.0x04.cc" ]
        && domainLlmGateway.networking.firewall.allowedTCPPorts == [ 80 443 ]
        && lib.hasInfix "handle /v1/*" domainLlmGateway.services.caddy.virtualHosts."llm.0x04.cc".extraConfig
        && !(lib.hasInfix "cerberus" domainLlmGateway.services.caddy.virtualHosts."llm.0x04.cc".extraConfig);
      message = "domain-0x04 did not publish only llm.0x04.cc on /v1/* without Cerberus";
    }
    {
      assertion = bokunopiDisabled.services.caddy.virtualHosts == { };
      message = "domain-bokunopi creates routes with all members disabled";
    }
    {
      assertion = bokunopiDisabled.networking.firewall.allowedTCPPorts == [ ];
      message = "domain-bokunopi opens public ingress with all members disabled";
    }
    {
      assertion = builtins.attrNames bokunopiEnabled.services.caddy.virtualHosts == [ "bokunopi.co" ];
      message = "domain-bokunopi did not create only the static-site route";
    }
    {
      assertion = lib.hasInfix "root * /srv/other-site-fixture"
        bokunopiEnabled.services.caddy.virtualHosts."bokunopi.co".extraConfig;
      message = "domain-bokunopi ignored its host's static content root";
    }
    {
      assertion = bokunopiEnabled.networking.firewall.allowedTCPPorts == [ 80 443 ];
      message = "domain-bokunopi ingress differs from ports 80 and 443";
    }
    {
      assertion = remotehostDisabled.services.caddy.virtualHosts == { };
      message = "domain-remotehost creates routes with all members disabled";
    }
    {
      assertion = remotehostDisabled.networking.firewall.allowedTCPPorts == [ ]
        && remotehostDisabled.networking.firewall.allowedUDPPorts == [ ];
      message = "domain-remotehost opens public ingress with all members disabled";
    }
    {
      assertion = builtins.attrNames remotehostEnabled.services.caddy.virtualHosts == [
        "jellyfin.remotehost.cc, jellyfin.remotehost.cc:44344, shota.zip:44344"
        "media.remotehost.cc"
        "shota.zip"
      ];
      message = "domain-remotehost did not create the Dufs and Jellyfin routes";
    }
    {
      assertion = streamOnly.networking.firewall.allowedTCPPorts == [ 80 443 18189 ]
        && streamOnly.networking.firewall.allowedUDPPorts == [ 18189 ]
        && lib.hasInfix "reverse_proxy 127.0.0.1:18889" streamOnly.services.caddy.virtualHosts."stream.shota.zip".extraConfig;
      message = "stream-only ingress must route to the gateway and open only HTTPS, HTTP and ICE";
    }
    {
      assertion = let
          hosts = streamWithJellyfin.services.caddy.virtualHosts;
          route = hosts."stream.shota.zip".extraConfig;
        in lib.hasInfix "handle /stream/*" route
          && lib.hasInfix "reverse_proxy 127.0.0.1:18889" route
          && !lib.hasInfix "localhost:8096" route
          && lib.hasInfix "reverse_proxy localhost:8096" hosts."shota.zip".extraConfig
          && !lib.hasInfix ":18889" hosts."shota.zip".extraConfig
          && streamWithJellyfin.serve.stream.additionalHosts == [ "stream.shota.zip" ];
      message = "stream ingress must delegate authentication to the gateway while preserving Jellyfin";
    }
    {
      assertion = remotehostEnabled.networking.firewall.allowedTCPPorts == [ 80 443 44344 ];
      message = "domain-remotehost ingress differs from ports 80, 443, and 44344";
    }
    {
      assertion =
        lib.hasInfix "curves x25519mlkem768 x25519 secp384r1"
          caddyTlsCurvesEnabled.services.caddy.virtualHosts."https.example".extraConfig
        && !(lib.hasInfix "curves"
          caddyTlsCurvesEnabled.services.caddy.virtualHosts."http://plain.example".extraConfig)
        && !(lib.hasInfix "curves"
          caddyTlsCurvesDisabled.services.caddy.virtualHosts."https.example".extraConfig);
      message = "serve-caddy must inject TLS curves only on HTTPS vhosts when enabled";
    }
  ];

  failures = map (result: result.message) (
    builtins.filter (result: !result.assertion) (serviceAssertions ++ domainAssertions)
  );
in
assert lib.assertMsg (lib.sort builtins.lessThan covered == exports)
  ''
    Classify each serve-* export exactly once.
    Missing: ${toString (lib.subtractLists covered exports)}
    Stale: ${toString (lib.subtractLists exports covered)}
    Duplicates: ${toString (lib.filter (n: lib.count (x: x == n) covered > 1) (lib.unique covered))}
  '';
assert pkgs.lib.assertMsg (failures == [ ])
  "serve-contracts:\n${builtins.concatStringsSep "\n" failures}";
pkgs.runCommand "serve-contracts-test" { } ''touch "$out"''
