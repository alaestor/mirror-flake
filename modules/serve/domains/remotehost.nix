/**
  Public remotehost media composition: Dufs downloads, Jellyfin and ephemeral WebRTC rooms.
*/
{ inputs, ... }:
{
  flake.modules.nixos.domain-remotehost =
    { config, lib, ... }:
    let
      dufsEnabled = config.serve.dufs.enable;
      jellyfinEnabled = config.serve.jellyfin.enable;
      stream = config.serve.stream;
      streamHost = "stream.${domain.secondary}";
      publicHttpEnabled = dufsEnabled || jellyfinEnabled || stream.enable;
      jellyfinProxy = "reverse_proxy localhost:${toString jellyfin.port}";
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
        serve-stream
      ];

      config = {
        serve.stream = lib.mkIf stream.enable {
          behindCaddy = true;
          additionalHosts = [ streamHost ];
        };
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
          "${domain.secondary}".extraConfig = ''
            respond /stream/* 410
            ${jellyfinProxy}
          '';
        }
        // lib.optionalAttrs stream.enable {
          "${streamHost}" = {
            logFormat = "output discard";
            extraConfig = ''
              handle_errors {
                respond 502
              }
              redir /stream /stream/ 308
              handle /stream/* {
                reverse_proxy 127.0.0.1:${toString stream.port} {
                  header_up X-Real-IP {remote_host}
                }
              }
              respond 404
            '';
          };
        };
      };
    };
}
