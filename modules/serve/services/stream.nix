/**
  Ephemeral WebRTC rooms. One unit owns the authorization gateway and its
  MediaMTX child so losing the in-memory grants also closes media sessions.
*/
{ inputs, self, ... }:
let
  mkStream = pkgs: pkgs.callPackage (self.data.path "serve/stream") { };
in
{
  perSystem =
    { pkgs, system, lib, ... }:
    let
      command = import "${self}/tests/lib/stream-fixture.nix" {
        inherit inputs system;
        keys = "/dev/stdin";
      };
      preview = pkgs.writeShellApplication {
        name = "stream-preview";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          web=data/serve/stream/web
          if [[ ! -f "$web/index.html" ]]; then
            echo "Run stream-preview from the flake root." >&2
            exit 1
          fi
          token=$(cat /proc/sys/kernel/random/uuid)
          digest=$(printf '%s' "$token" | sha512sum | cut -d ' ' -f1)
          echo "http://localhost:18089/stream/  Host token: $token"
          exec ${command} -web-dir "$web" <<< "{\"keys\":{\"preview\":\"$digest\"}}"
        '';
      };
    in
    {
      packages.stream = mkStream pkgs;
      apps.stream-preview = {
        meta.description = "Preview Stream with local web assets and a disposable host token";
        program = lib.getExe preview;
      };
    };

  flake.modules.nixos.serve-stream =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.serve.stream;
      media = "${cfg.mediaAddress}:${toString cfg.mediaPort}";
      ipv4 = value:
        let octets = lib.splitString "." value;
        in lib.length octets == 4 && lib.all (s:
          builtins.match "0|[1-9][0-9]{0,2}" s != null && lib.toInt s <= 255
        ) octets;
      validHost = value: ipv4 value || (
        builtins.stringLength value <= 253 && builtins.match "[0-9.]+" value == null
        && lib.all (s: builtins.match "[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?" s != null)
          (lib.splitString "." value)
      );
      relay = pkgs.writeText "stream-mediamtx.yml" (
        builtins.toJSON {
          rtsp = false;
          rtmp = false;
          hls = false;
          srt = false;
          moq = false;
          api = true;
          apiAddress = "127.0.0.1:${toString cfg.apiPort}";
          webrtcAddress = "127.0.0.1:${toString cfg.signalingPort}";
          # OBS can connect before its encoder produces the first packets.
          webrtcTrackGatherTimeout = "10s";
          webrtcLocalUDPAddress = media;
          webrtcLocalTCPAddress = media;
          webrtcIPsFromInterfaces = false;
          webrtcAllowOrigins = [ ];
          webrtcAdditionalHosts = cfg.additionalHosts;
          # The gateway injects a fresh password into the child's environment.
          authInternalUsers = [
            {
              user = "stream";
              permissions = map (action: { inherit action; }) [
                "api"
                "publish"
                "read"
              ];
            }
          ];
          paths = { };
        }
      );
    in
    {
      imports = [
        self.modules.nixos.service-hardening
        self.modules.nixos.webrtc-sender
      ];

      options.serve.stream = {
        enable = lib.mkEnableOption "ephemeral streaming rooms";
        package = lib.mkOption {
          type = lib.types.package;
          default = mkStream pkgs;
          defaultText = lib.literalExpression "stream";
        };
        behindCaddy = lib.mkEnableOption "trusting X-Real-IP from local Caddy";
        keysFile = lib.mkOption {
          type = lib.types.addCheck lib.types.str (lib.hasPrefix "/");
          description = "Runtime path of the JSON host keys file.";
        };
        port = lib.mkOption { type = lib.types.port; };
        apiPort = lib.mkOption { type = lib.types.port; };
        signalingPort = lib.mkOption { type = lib.types.port; };
        mediaPort = lib.mkOption { type = lib.types.port; };
        mediaAddress = lib.mkOption {
          type = lib.types.addCheck lib.types.str (s: ipv4 s && s != "0.0.0.0");
          default = "127.0.0.1";
        };
        additionalHosts = lib.mkOption {
          type = lib.types.nonEmptyListOf (lib.types.addCheck lib.types.str validHost);
          default = [ cfg.mediaAddress ];
          description = "ICE candidates to advertise, independent of the IPv4 bind address.";
        };
        idleSeconds = lib.mkOption {
          type = lib.types.ints.positive;
          default = 600;
          description = "Room lifetime without a live publisher.";
        };
      };

      config = lib.mkIf cfg.enable {
        assertions = [
          {
            assertion = lib.length (lib.unique [ cfg.port cfg.apiPort cfg.signalingPort cfg.mediaPort ]) == 4;
            message = "Stream requires distinct gateway, API, signaling and ICE ports.";
          }
        ];
        webrtcSender.enable = lib.mkDefault true;
        serviceHardening.units.stream = { };
        systemd.services.stream = {
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          serviceConfig = {
            LoadCredential = "keys:${cfg.keysFile}";
            ExecStart = lib.concatStringsSep " " ([
              (lib.getExe cfg.package)
              "-listen 127.0.0.1:${toString cfg.port}"
              "-keys %d/keys"
              "-idle ${toString cfg.idleSeconds}s"
              "-mediamtx ${lib.getExe pkgs.mediamtx}"
              "-config ${relay}"
            ] ++ lib.optional cfg.behindCaddy "-proxy 127.0.0.1");
            Restart = "on-failure";
            RestartSec = 3;
            KillMode = "control-group";
            DynamicUser = true;
            NoNewPrivileges = true;
            CapabilityBoundingSet = "";
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            PrivateDevices = true;
            ProtectKernelModules = true;
            ProtectKernelLogs = true;
            ProtectClock = true;
            ProtectHostname = true;
            ProtectProc = "invisible";
            RestrictNamespaces = true;
            ProtectKernelTunables = true;
            ProtectControlGroups = true;
            RestrictSUIDSGID = true;
            RestrictAddressFamilies = [
              "AF_UNIX"
              "AF_INET"
              "AF_INET6"
              "AF_NETLINK"
            ];
            MemoryDenyWriteExecute = true;
          };
        };
      };
    };
}
