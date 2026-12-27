/**
  Single-stream WebRTC relay. A local proxy owns viewer authentication and
  forwards publisher addresses; only designated networks may publish via WHIP.
*/
{ self, ... }:
{
  flake.modules.nixos.serve-mediamtx =
    { config, lib, ... }:
    let
      cfg = config.serve.mediamtx;
      media = "${cfg.mediaAddress}:${toString cfg.mediaPort}";
    in
    {
      imports = [
        self.modules.nixos.service-hardening
        self.modules.nixos.webrtc-sender
      ];

      options.serve.mediamtx = {
        enable = lib.mkEnableOption "the MediaMTX WebRTC relay";
        port = lib.mkOption { type = lib.types.port; };
        mediaPort = lib.mkOption { type = lib.types.port; };
        mediaAddress = lib.mkOption {
          type = lib.types.nonEmptyStr;
          default = "127.0.0.1";
        };
        additionalHosts = lib.mkOption {
          type = lib.types.listOf lib.types.nonEmptyStr;
          default = [ ];
        };
        publisherNetworks = lib.mkOption {
          type = lib.types.nonEmptyListOf lib.types.nonEmptyStr;
          description = "Source networks allowed to publish through the loopback proxy.";
        };
      };

      config = lib.mkIf cfg.enable {
        webrtcSender.enable = lib.mkDefault true;
        serviceHardening.units.mediamtx = { };
        services.mediamtx = {
          enable = true;
          settings = {
            rtsp = false;
            rtmp = false;
            hls = false;
            srt = false;
            moq = false;
            webrtcAddress = "127.0.0.1:${toString cfg.port}";
            # OBS can connect before its encoder produces the first packets.
            webrtcTrackGatherTimeout = "10s";
            webrtcLocalUDPAddress = media;
            webrtcLocalTCPAddress = media;
            webrtcIPsFromInterfaces = false;
            webrtcAdditionalHosts = [ cfg.mediaAddress ] ++ cfg.additionalHosts;
            webrtcTrustedProxies = [ "127.0.0.1" ];
            authInternalUsers = [
              {
                user = "any";
                permissions = [ { action = "read"; path = "stream"; } ];
              }
              {
                user = "any";
                ips = cfg.publisherNetworks;
                permissions = [ { action = "publish"; path = "stream"; } ];
              }
            ];
            paths.stream.overridePublisher = false;
          };
        };

        systemd.services.mediamtx = {
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          restartTriggers = [ config.environment.etc."mediamtx.yaml".source ];
          serviceConfig = {
            NoNewPrivileges = true;
            CapabilityBoundingSet = "";
            ProtectSystem = "strict";
            ProtectHome = true;
            PrivateTmp = true;
            PrivateDevices = true;
            ProtectKernelModules = true;
            ProtectKernelTunables = true;
            ProtectControlGroups = true;
            RestrictSUIDSGID = true;
            RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK" ];
            MemoryDenyWriteExecute = true;
          };
        };
      };
    };
}
