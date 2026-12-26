/**
  Public remotehost media composition: Dufs downloads, Jellyfin and a password-protected WebRTC stream.
*/
{ inputs, ... }:
{
  flake.modules.nixos.domain-remotehost =
    { config, lib, pkgs, ... }:
    let
      dufsEnabled = config.serve.dufs.enable;
      jellyfinEnabled = config.serve.jellyfin.enable;
      stream = config.serve.mediamtx;
      authFile = config.domain.remotehost.streamAuthFile;
      prepareLogin = stream.enable && authFile != null;
      publicHttpEnabled = dufsEnabled || jellyfinEnabled || stream.enable;
      jellyfinProxy = "reverse_proxy localhost:${toString jellyfin.port}";
      streamProxy = ''
        reverse_proxy 127.0.0.1:${toString stream.port} {
          header_up -Authorization
        }
      '';

      dufs = config.serve.dufs;
      jellyfin = config.serve.jellyfin;
      ports = inputs.self.fleet.ports.shared;
      jellyfinAltPort = toString ports.jellyfin-https-alt;

      domain = {
        primary = "remotehost.cc";
        secondary = "shota.zip"; # TODO(dns): may become primary domain for media in the future; shorter to type, meme-factor memorability
      };
    in
    {
      imports = with inputs.self.modules.nixos; [
        serve-dufs
        serve-jellyfin
        serve-mediamtx
      ];

      options.domain.remotehost.streamAuthFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Runtime file containing only STREAM_HASH=<bcrypt hash> (cost 10–14); invalid input disables viewing.";
      };

      config = {
        serve.mediamtx.additionalHosts = lib.mkIf stream.enable [ domain.secondary ];
        # A bad or missing credential must not take unrelated sites offline.
        systemd.services.stream-auth = lib.mkIf prepareLogin {
          description = "Validate the stream viewer login for Caddy";
          before = [ "caddy.service" ];
          wantedBy = [ "caddy.service" ];
          partOf = [ "caddy.service" ];
          unitConfig.ConditionPathExists = authFile;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            DynamicUser = true;
            PrivateNetwork = true;
            PrivateDevices = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            CapabilityBoundingSet = "";
            LoadCredential = "stream:${authFile}";
            RuntimeDirectory = "stream-auth";
            RuntimeDirectoryMode = "0700";
            UMask = "0077";
            ExecStart = pkgs.writeShellScript "stream-auth" (inputs.self.data.read "serve/caddy/stream-auth.sh");
          };
        };
        systemd.services.caddy.serviceConfig.EnvironmentFile =
          lib.mkIf prepareLogin [ "-/run/stream-auth/viewer.env" ];

        services.caddy.extraConfig = lib.mkIf prepareLogin ''
          (stream-offline) {
            respond 503
          }
          (stream-login) {
            basic_auth {
              friends {$STREAM_BCRYPT}
            }
            ${streamProxy}
          }
        '';

        networking.firewall.allowedTCPPorts =
          lib.optionals publicHttpEnabled [
            ports.caddy-http
            ports.caddy-https
          ]
          ++ lib.optional jellyfinEnabled ports.jellyfin-https-alt
          ++ lib.optional stream.enable stream.mediaPort;
        networking.firewall.allowedUDPPorts = lib.optional stream.enable stream.mediaPort;

        services.caddy.virtualHosts = lib.optionalAttrs dufsEnabled {
          "media.${domain.primary}" = {
            serverAliases = [ "download.${domain.secondary}" ];
            extraConfig = ''
              handle_path /.cerberus/* {
                cerberus_endpoint
              }
              @challenge {
                not path /.cerberus/*
              }
              cerberus @challenge {
                base_url "/.cerberus"
              }
              reverse_proxy ${dufs.address}:${toString dufs.port}
            '';
          };
        }
        // lib.optionalAttrs jellyfinEnabled {
          "jellyfin.${domain.primary}, jellyfin.${domain.primary}:${jellyfinAltPort}, ${domain.secondary}:${jellyfinAltPort}".extraConfig = jellyfinProxy;
        }
        // lib.optionalAttrs (stream.enable || jellyfinEnabled) {
          "${domain.secondary}".extraConfig = lib.optionalString stream.enable ''
            redir /stream /stream/ 308
            @publisher {
              path /stream/whip /stream/whip/*
              remote_ip ${lib.concatStringsSep " " stream.publisherNetworks}
            }
            handle @publisher {
              ${streamProxy}
            }
            @viewer path /stream/ /stream/reader.js /stream/whep /stream/whep/*
            handle @viewer {
              ${if authFile == null then "respond 503" else "import {$STREAM_GATE:stream-offline}"}
            }
            @unknownStream path /stream/*
            handle @unknownStream {
              respond 404
            }
          '' + (if jellyfinEnabled then jellyfinProxy else "respond 404");
        };
      };
    };
}
