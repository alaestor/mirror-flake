/**
  Public 0x04.cc domain composition: static site, Matrix, Cinny, Headscale,
  Forgejo (with its Cerberus challenge-page exemption), and the API-keyed LLM
  inference gateway.

  Headscale and Headplane advertise the fleet's coordination URL only when
  enabled. Tailnet DNS policy remains a host concern.
*/
{ config, inputs, ... }:
let
  coordinationUrl = config.flake.fleet.tailnets."0x04cc".coordinationUrl;
in
{
  flake.modules.nixos.domain-0x04 =
    { config, lib, ... }:
    let
      domain = "0x04.cc";
      matrixDomain = "matrix.${domain}";

      staticSiteEnabled = config.serve.static-site-0x04.enable;
      matrixEnabled = config.serve.matrix.enable;
      cinnyEnabled = config.serve.cinny.enable;
      headscaleEnabled = config.serve.headscale.enable;
      forgejoEnabled = config.serve.forgejo.enable;
      llmGatewayEnabled = config.serve.llm-gateway.enable;
      publicHttpEnabled =
        staticSiteEnabled
        || matrixEnabled
        || cinnyEnabled
        || headscaleEnabled
        || forgejoEnabled
        || llmGatewayEnabled;

      forgejo = config.serve.forgejo;
      llmGateway = config.serve.llm-gateway;
      llmGatewayUpstream =
        if llmGateway.address == "::1" then
          "[::1]:${toString llmGateway.port}"
        else
          "${llmGateway.address}:${toString llmGateway.port}";

      matrix = config.serve.matrix;
      ports = inputs.self.fleet.ports.shared;
      federationPort = toString ports.matrix-federation;
      matrixVirtualHost =
        if matrixEnabled then
          "${matrixDomain}, ${matrixDomain}:${federationPort}"
        else
          matrixDomain;
      headscale = config.services.headscale;
      headplane = config.services.headplane;
      adminAllowedCIDRs = config.serve.headscale.adminAllowedCIDRs;
      adminRoute =
        if adminAllowedCIDRs == [ ] then
          ''
            @headplane-admin path /admin*
            handle @headplane-admin {
              respond "Headplane is not published" 403
            }
          ''
        else
          ''
            @headplane-admin-private {
              path /admin*
              remote_ip ${lib.concatStringsSep " " adminAllowedCIDRs}
            }
            handle @headplane-admin-private {
              reverse_proxy ${headplane.settings.server.host}:${toString headplane.settings.server.port}
            }

            @headplane-admin path /admin*
            handle @headplane-admin {
              respond "Forbidden" 403
            }
          '';
    in
    {
      imports = with inputs.self.modules.nixos; [
        serve-headscale
        serve-matrix
        serve-cinny
        serve-static-site-0x04
        serve-forgejo
        serve-llm-gateway
      ];

      serve = {
        matrix.serverName = lib.mkIf matrixEnabled domain;
        cinny.homeserver = lib.mkIf cinnyEnabled domain;
        forgejo.domain = lib.mkIf forgejoEnabled "git.${domain}";
        llm-gateway.domain = lib.mkIf llmGatewayEnabled (lib.mkDefault "llm.${domain}");
      };

      networking.firewall.allowedTCPPorts =
        lib.optionals publicHttpEnabled [
          ports.caddy-http
          ports.caddy-https
        ]
        ++ lib.optional matrixEnabled ports.matrix-federation;

      services.headscale.settings.server_url = lib.mkIf headscaleEnabled (
        lib.mkDefault coordinationUrl
      );
      services.headplane.settings = lib.mkIf headscaleEnabled {
        server.base_url = lib.mkDefault coordinationUrl;
        headscale.public_url = lib.mkDefault coordinationUrl;
      };

      services.caddy.virtualHosts = lib.optionalAttrs (staticSiteEnabled || matrixEnabled) {
        "${domain}".extraConfig = ''
          ${lib.optionalString matrixEnabled ''
            handle /.well-known/matrix/server {
              header Content-Type application/json
              respond `{"m.server": "${matrixDomain}:${federationPort}"}` 200
            }

            handle /.well-known/matrix/client {
              @options method OPTIONS
              respond @options 204
              header {
                Content-Type application/json
                Access-Control-Allow-Origin *
                Access-Control-Allow-Methods "GET, OPTIONS"
                Access-Control-Allow-Headers "Origin, X-Requested-With, Content-Type, Accept, Authorization"
                Access-Control-Max-Age 1728000
              }
              respond `{"m.homeserver": {"base_url": "https://${matrixDomain}"}}` 200
            }

            handle /.well-known/matrix/support {
              header Content-Type application/json
              respond `{"contacts":[{"role":"m.role.admin","email_address":"admin@${domain}","matrix_id":"@administrator:${domain}"}]}` 200
            }
          ''}
          ${lib.optionalString staticSiteEnabled ''
            handle {
              root * ${config.serve.static-site-0x04.root}
              try_files {path} /index.html
              file_server
            }
          ''}
        '';
      }
      // lib.optionalAttrs (matrixEnabled || cinnyEnabled) {
        "${matrixVirtualHost}".extraConfig = ''
          ${lib.optionalString matrixEnabled ''
            handle /_matrix/* {
              reverse_proxy ${matrix.address}:${toString matrix.port}
            }
            handle /_synapse/client/* {
              reverse_proxy ${matrix.address}:${toString matrix.port}
            }

            request_body {
              max_size ${toString matrix.maxRequestSize}B
            }
          ''}
          ${lib.optionalString cinnyEnabled ''
            handle_path /.cerberus/* {
              cerberus_endpoint
            }
            @challenge {
              not path /.cerberus/*
              not path /_matrix/*
              not path /_synapse/*
            }
            cerberus @challenge {
              base_url "/.cerberus"
            }

            handle {
              root * ${config.serve.cinny.package}
              try_files {path} /index.html
              file_server
            }
          ''}
        '';
      }
      // lib.optionalAttrs headscaleEnabled {
        "headscale.${domain}".extraConfig = ''
          ${adminRoute}

          handle {
            reverse_proxy ${headscale.address}:${toString headscale.port}
          }
        '';
      }
      // lib.optionalAttrs forgejoEnabled {
        "${forgejo.domain}".extraConfig = ''
          handle_path /.cerberus/* {
            cerberus_endpoint
          }
          @challenge {
            not path /.cerberus/*
            # Git Smart HTTP (clone/fetch/push) and LFS transfer can't
            # solve a JS challenge; neither can API/CLI/CI consumers.
            not path /*/*/info/refs
            not path /*/*/git-upload-pack
            not path /*/*/git-receive-pack
            not path_regexp ^/[^/]+/[^/]+/info/lfs(/|$)
            not path_regexp ^/api/v1(/|$)
          }
          cerberus @challenge {
            base_url "/.cerberus"
          }
          reverse_proxy ${forgejo.address}:${toString forgejo.port}
        '';
      }
      // lib.optionalAttrs llmGatewayEnabled {
        "${llmGateway.domain}".extraConfig = ''
          request_body {
            max_size ${toString llmGateway.maxRequestBytes}B
          }

          handle /v1/* {
            reverse_proxy ${llmGatewayUpstream} {
              # SSE flushes immediately by default. Negative flush intervals
              # would keep inference running after client disconnects.
              transport http {
                response_header_timeout ${llmGateway.upstreamTimeout}
                read_timeout ${llmGateway.upstreamTimeout}
                write_timeout 60s
              }
            }
          }

          handle {
            respond 404
          }
        '';
      };
    };
}
