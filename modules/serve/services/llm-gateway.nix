/**
  API-keyed OpenAI-compatible inference gateway for private backends.

  Listens on loopback by default and aggregates `/v1/models` from configured
  private inference backends (for example, tailnet LLM hosts). Requests are
  authenticated with constant-time SHA-256 key verification, restricted by
  per-key model/backend allowlists, bounded by concurrency and RPM limits, and
  streamed upstream with `Authorization` stripped and `Host` rewritten.

  API keys live in a required runtime JSON file supplied via systemd
  `LoadCredential` (normally agenix). Invalid or empty key files fail startup.
  A service-owned AppArmor profile confines the stateless daemon to its binary,
  generated config, runtime credential, DNS/TLS files, and network sockets.
*/
{ self, ... }:
{
  flake.modules.nixos.serve-llm-gateway =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.serve.llm-gateway;
      absolutePath = lib.types.addCheck lib.types.str (lib.hasPrefix "/");

      defaultPackage = pkgs.stdenvNoCC.mkDerivation {
        pname = "llm-gateway";
        version = "0.1.0";
        src = self.data.path "serve/llm-gateway";
        nativeBuildInputs = [ pkgs.go ];
        doCheck = true;

        buildPhase = ''
          runHook preBuild
          export GOCACHE="$TMPDIR/go-cache"
          export GOPATH="$TMPDIR/go"
          export CGO_ENABLED=0
          go build -trimpath -o llm-gateway .
          runHook postBuild
        '';

        checkPhase = ''
          runHook preCheck
          export GOCACHE="$TMPDIR/go-cache"
          export GOPATH="$TMPDIR/go"
          export CGO_ENABLED=0
          go test -v ./...
          runHook postCheck
        '';

        installPhase = ''
          runHook preInstall
          install -Dm755 llm-gateway "$out/bin/llm-gateway"
          runHook postInstall
        '';

        meta.mainProgram = "llm-gateway";
      };

      listenAddress =
        if cfg.address == "::1" then
          "[::1]:${toString cfg.port}"
        else
          "${cfg.address}:${toString cfg.port}";

      configFile = pkgs.writeText "llm-gateway-config.json" (
        builtins.toJSON {
          listen = listenAddress;
          inherit (cfg)
            pollInterval
            probeTimeout
            upstreamTimeout
            maxInferenceDuration
            maxResponseBytes
            maxRequestBytes
            ;
          backends = lib.mapAttrsToList (name: backend: {
            inherit name;
            inherit (backend)
              url
              hostHeader
              priority
              maxConcurrent
              ;
          }) cfg.backends;
        }
      );

      backendType = lib.types.submodule {
        options = {
          url = lib.mkOption {
            type = lib.types.nonEmptyStr;
            example = "http://armatus.tailnet.0x04.cc:8080";
            description = "Final HTTP(S) base URL without credentials, query or fragment. Discovery will not follow redirects.";
          };

          hostHeader = lib.mkOption {
            type = lib.types.str;
            default = "";
            example = "armatus.tailnet.0x04.cc";
            description = "Explicit HTTP `Host` header sent upstream (defaults to the backend URL's host:port).";
          };

          priority = lib.mkOption {
            type = lib.types.int;
            default = 100;
            description = "Routing priority (lower wins) when multiple online backends advertise the same model ID.";
          };

          maxConcurrent = lib.mkOption {
            type = lib.types.ints.unsigned;
            default = 0;
            description = "Maximum concurrent inference requests forwarded to this backend (`0` for no backend-wide cap).";
          };
        };
      };
    in
    {
      imports = [ self.modules.nixos.service-hardening ];

      options.serve.llm-gateway = {
        enable = lib.mkEnableOption "API-keyed OpenAI-compatible LLM inference gateway";

        domain = lib.mkOption {
          type = lib.types.nullOr lib.types.nonEmptyStr;
          default = null;
          description = "Public hostname used when published through a domain composition.";
        };

        address = lib.mkOption {
          type = lib.types.enum [
            "127.0.0.1"
            "::1"
          ];
          default = "127.0.0.1";
          description = "Loopback listener address behind the reverse proxy.";
        };

        port = lib.mkOption {
          type = lib.types.ints.between 1024 65535;
          default = 8088;
          description = "Private HTTP listener port.";
        };

        keysFile = lib.mkOption {
          type = lib.types.nullOr absolutePath;
          default = null;
          description = ''
            Required runtime JSON file declaring API keys and per-key limits,
            read by systemd through `LoadCredential` so its source can remain
            root-owned (`0400`, normally managed via agenix). Keep keys out of
            the Nix store.
          '';
        };

        backends = lib.mkOption {
          type = lib.types.attrsOf backendType;
          default = { };
          description = "Named OpenAI-compatible inference backends polled and routed by the gateway.";
        };

        pollInterval = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "10s";
          description = "Go duration between background `/v1/models` polls, from 1s to 24h.";
        };

        probeTimeout = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "2s";
          description = "Positive Go duration up to 1h for each backend `/v1/models` probe.";
        };

        upstreamTimeout = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "10m";
          description = "Positive Go duration up to 1h for upstream response headers and each subsequent idle read. Allow for prefill and image generation.";
        };

        maxInferenceDuration = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "1h";
          description = "Positive Go duration limiting each upstream inference request, including active streams.";
        };

        maxResponseBytes = lib.mkOption {
          type = lib.types.ints.positive;
          default = self.lib.units.IEC.bytes.MiB 64;
          description = "Maximum non-image inference response body in bytes, including SSE framing.";
        };

        maxRequestBytes = lib.mkOption {
          type = lib.types.ints.between 1 (self.lib.units.IEC.bytes.MiB 32);
          default = self.lib.units.IEC.bytes.MiB 32;
          description = "Maximum JSON or multipart request body size in bytes, including multipart framing.";
        };

        package = lib.mkOption {
          type = lib.types.package;
          default = defaultPackage;
          defaultText = lib.literalExpression "llm-gateway";
          description = "Gateway binary package.";
        };
      };

      config = lib.mkIf cfg.enable {
        serviceHardening.units.llm-gateway = { };

        assertions = [
          {
            assertion = cfg.keysFile != null;
            message = "serve.llm-gateway requires a runtime keysFile; unauthenticated serving is not supported.";
          }
          {
            assertion = cfg.backends != { };
            message = "serve.llm-gateway requires at least one configured backend.";
          }
          {
            assertion = builtins.all (
              name: builtins.match "[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}" name != null
            ) (builtins.attrNames cfg.backends);
            message = "serve.llm-gateway backend names must be 1–64 characters, start with an alphanumeric character and use only letters, digits, dots, underscores, or hyphens.";
          }
        ];

        security.apparmor = {
          enable = true;
          policies.serve-llm-gateway.profile = ''
            profile serve-llm-gateway flags=(attach_disconnected) {
              ${lib.getExe cfg.package} rix,
              ${configFile} r,
              ${builtins.storeDir}/** r,
              /run/credentials/llm-gateway.service/keys r,
              /etc/hosts r,
              /etc/resolv.conf r,
              /etc/nsswitch.conf r,
              /etc/ssl/** r,
              /etc/localtime r,
              /proc/** r,
              /sys/** r,
              /dev/null rw,
              /dev/urandom r,
              network inet stream,
              network inet dgram,
              network inet6 stream,
              network inet6 dgram,
              signal (receive) peer=unconfined,
              signal (send, receive) peer=serve-llm-gateway,
            }
          '';
        };

        users.groups.llm-gateway = { };
        users.users.llm-gateway = {
          isSystemUser = true;
          group = "llm-gateway";
          description = "API-keyed LLM inference gateway";
        };

        systemd.services.llm-gateway = {
          environment.GOMEMLIMIT = "768MiB";
          enable = true;
          description = "API-keyed OpenAI-compatible LLM inference gateway";
          wantedBy = [ "multi-user.target" ];
          requires = [ "apparmor.service" ];
          after = [
            "network-online.target"
            "apparmor.service"
          ];
          wants = [ "network-online.target" ];
          unitConfig.AssertSecurity = "apparmor";
          serviceConfig = {
            ExecStart = "${lib.getExe cfg.package} --config ${configFile} --keys /run/credentials/llm-gateway.service/keys";
            Restart = "on-failure";
            RestartSec = "5s";
            MemoryHigh = "1G";
            MemoryMax = "1536M";
            LogRateLimitIntervalSec = "30s";
            LogRateLimitBurst = 300;
            AppArmorProfile = "serve-llm-gateway";
            User = "llm-gateway";
            Group = "llm-gateway";
            LoadCredential = [ "keys:${cfg.keysFile}" ];
            UMask = "0077";
            NoNewPrivileges = true;
            CapabilityBoundingSet = "";
            AmbientCapabilities = "";
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            PrivateDevices = true;
            ReadOnlyPaths = [ "/run" ];
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectKernelLogs = true;
            ProtectControlGroups = true;
            ProtectClock = true;
            ProtectHostname = true;
            ProtectProc = "invisible";
            ProcSubset = "pid";
            RestrictNamespaces = true;
            RestrictSUIDSGID = true;
            RestrictRealtime = true;
            LockPersonality = true;
            MemoryDenyWriteExecute = true;
            SystemCallArchitectures = "native";
            SystemCallFilter = [ "@system-service" ];
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
            ];
          };
        };
      };
    };
}
