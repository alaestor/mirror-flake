/**
  Private HTTP Nix binary cache backed by the host's Nix store via nix-serve-ng.

  Exports `flake.modules.nixos.serve-nix-cache`. Importing it has no effect;
  `serve.nix-cache.enable` must be set explicitly. A socket bound to the
  selected private interface forwards requests to the loopback daemon.
  The host owns the interface-scoped firewall rule.
*/
{ inputs, self, ... }:

{
  flake.modules.nixos.serve-nix-cache =
    { config, lib, pkgs, ... }:
    let
      cfg = config.serve.nix-cache;
      # The cache supplies defaults; the signer resolves host overrides.
      keyName = config.nix-store-signing.keyName;
      secret = self.secrets.nixStoreSigning keyName;
      device = "sys-subsystem-net-devices-${lib.replaceStrings [ "-" ] [ "\\x2d" ] cfg.privateInterface}.device";
    in
    {
      imports = with inputs.self.modules.nixos; [ nix-store-signing service-hardening ];

      options.serve.nix-cache = {
        enable = lib.mkEnableOption "the private HTTP Nix binary cache";
        port = lib.mkOption {
          type = lib.types.port;
          default = 5000;
          description = "Cache port on the selected private interface.";
        };
        backendPort = lib.mkOption {
          type = lib.types.port;
          default = 15000;
          description = "Loopback port on which nix-serve listens.";
        };
        privateInterface = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "tailscale0";
          description = "Private network device to which the cache listener is bound.";
        };
        authority = lib.mkOption {
          type = lib.types.str;
          default = config.networking.fqdn;
          defaultText = lib.literalExpression "config.networking.fqdn";
          description = "DNS-like signing authority of this cache.";
        };
        rotation = lib.mkOption {
          type = lib.types.ints.positive;
          default = 1;
          description = "Cache signing-key rotation counter.";
        };
      };

      config = lib.mkIf cfg.enable {
        assertions = [{
          assertion = cfg.port != cfg.backendPort;
          message = "serve.nix-cache: port and backendPort must be distinct.";
        }];
        nix-store-signing = {
          enable = true;
          authority = lib.mkDefault cfg.authority;
          rotation = lib.mkDefault cfg.rotation;
        };

        # `secret.exists` is a pathExists probe against the flake source, so
        # an untracked-but-present ciphertext also reads as absent here.
        # Either way, enabling this service with no usable key must not
        # silently no-op: run `nix run .#provision-nix-store-signing-key`.
        warnings = lib.optional (!secret.exists) ''
          serve.nix-cache: signing key for "${keyName}" is absent (${secret.subpath}); nix-serve was not enabled. Run `nix run .#provision-nix-store-signing-key`.
        '';

        services.nix-serve = lib.mkIf secret.exists {
          enable = true;
          # Legacy nix-serve requires Perl bindings removed in Nix 2.35.
          package = lib.mkDefault pkgs.nix-serve-ng;
          bindAddress = "127.0.0.1";
          port = cfg.backendPort;
          openFirewall = false;
          secretKeyFile = config.nix-store-signing.secretPath;
        };

        # Give systemd a mount point to mask even on hosts without /media.
        # Do not change permissions or ownership on an existing mount point.
        systemd.tmpfiles.rules = lib.mkIf secret.exists [ "d /media :0755 :root :root -" ];

        serviceHardening.units.nix-serve = lib.mkIf secret.exists {
          exceptions.MemoryDenyWriteExecute =
            "nix-serve-ng's Haskell runtime linker needs executable memory when serving NARs.";
        };
        serviceHardening.units.nix-cache-proxy = lib.mkIf secret.exists { };

        systemd.services.nix-serve = lib.mkIf secret.exists {
          after = [ "agenix.service" ];
          serviceConfig = {
            NoNewPrivileges = true;
            CapabilityBoundingSet = "";
            AmbientCapabilities = "";
            ProtectSystem = "strict";
            ProtectHome = true;
            # Only the store and daemon socket are needed, not NAS shares
            # or other mounted user data. Root supplies the signing credential.
            InaccessiblePaths = [ "/mnt" "/media" ];
            PrivateTmp = true;
            PrivateDevices = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectKernelLogs = true;
            ProtectControlGroups = true;
            ProtectClock = true;
            ProtectHostname = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            LockPersonality = true;
            RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
            ReadOnlyPaths = [ "/run" ];
          };
        };

        systemd.sockets.nix-cache-proxy = lib.mkIf secret.exists {
          # Start on interface appearance, without holding up boot.
          wantedBy = [ device ];
          socketConfig = {
            ListenStream = "${if config.networking.enableIPv6 then "[::]" else "0.0.0.0"}:${toString cfg.port}";
            BindToDevice = cfg.privateInterface;
          } // lib.optionalAttrs config.networking.enableIPv6 {
            BindIPv6Only = "both";
          };
        };
        systemd.services.nix-cache-proxy = lib.mkIf secret.exists {
          requires = [ "nix-serve.service" ];
          bindsTo = [ "nix-cache-proxy.socket" ];
          after = [ "nix-serve.service" "nix-cache-proxy.socket" ];
          serviceConfig = {
            ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 127.0.0.1:${toString cfg.backendPort}";
            DynamicUser = true;
            NoNewPrivileges = true;
            CapabilityBoundingSet = "";
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            PrivateDevices = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectKernelLogs = true;
            ProtectControlGroups = true;
            RestrictSUIDSGID = true;
            RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
            MemoryDenyWriteExecute = true;
          };
        };
        systemd.services.nix-cache-listener = lib.mkIf secret.exists {
          # Also start the socket on activation if the device already exists.
          wantedBy = [ "multi-user.target" ];
          unitConfig.ConditionPathExists = "/sys/class/net/${cfg.privateInterface}";
          restartTriggers = [ cfg.privateInterface (toString cfg.port) ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${pkgs.systemd}/bin/systemctl --no-block start nix-cache-proxy.socket";
          };
        };
      };
    };
}
