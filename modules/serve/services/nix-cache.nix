/**
  Private HTTP Nix binary cache backed by the host's Nix store via nix-serve-ng.

  Exports `flake.modules.nixos.serve-nix-cache`. Importing it has no effect;
  `serve.nix-cache.enable` must be set explicitly. The listener is exposed only
  through the configured private firewall interface.
*/
{ inputs, self, ... }:

{
  flake.modules.nixos.serve-nix-cache =
    { config, lib, pkgs, ... }:
    let
      cfg = config.serve.nix-cache;
      keyName = "${cfg.authority}-${toString cfg.rotation}";
      secret = self.secrets.nixStoreSigning keyName;
    in
    {
      imports = with inputs.self.modules.nixos; [ nix-store-signing service-hardening ];

      options.serve.nix-cache = {
        enable = lib.mkEnableOption "the private HTTP Nix binary cache";
        address = lib.mkOption {
          type = lib.types.str;
          default = "0.0.0.0";
          description = "Address on which nix-serve listens.";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 5000;
          description = "Port on which nix-serve listens.";
        };
        privateInterface = lib.mkOption {
          type = lib.types.str;
          default = "tailscale0";
          description = "Private interface allowed through the firewall.";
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
          bindAddress = cfg.address;
          inherit (cfg) port;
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

        networking.firewall.interfaces.${cfg.privateInterface}.allowedTCPPorts =
          lib.optional secret.exists cfg.port;
      };
    };
}
