{ inputs, pkgs, system }:
let
  lib = inputs.nixpkgs.lib;
  ports = {
    forgejo = 18581;
    gateway = 18583;
    matrix = 18584;
    headscale = 18585;
    headplane = 18586;
    stream = 18587;
  };
  fixture = adminAllowedCIDRs: (lib.nixosSystem {
    inherit system;
    modules = [
      inputs.self.modules.nixos.serve-caddy
      inputs.self.modules.nixos.domain-0x04
      inputs.self.modules.nixos.domain-remotehost
      {
        domain.remotehost.streamAuthFile = "/run/secrets/fixture-stream.env";
        serve = {
          mediamtx = {
            enable = true;
            port = ports.stream;
            mediaPort = 18189;
            publisherNetworks = [ "192.0.2.0/24" ];
          };
          caddy.enable = true;
          static-site-0x04 = {
            enable = true;
            root = toString (pkgs.writeTextDir "index.html" "static-fixture");
          };
          headscale = { enable = true; inherit adminAllowedCIDRs; };
          forgejo = { enable = true; port = ports.forgejo; };
          llm-gateway = {
            enable = true;
            port = ports.gateway;
            keysFile = "/run/secrets/fixture-llm-gateway-keys.json";
            backends.fixture.url = "http://127.0.0.1:18582";
          };
          matrix = { enable = true; port = ports.matrix; };
          cinny.enable = true;
        };
        services = {
          headscale.port = ports.headscale;
          headplane.settings.server.port = ports.headplane;
        };
      }
    ];
  }).config;
  denied = fixture [ ];
  allowed = fixture [ "127.0.0.1/32" ];
  otherNetwork = fixture [ "192.0.2.0/24" ];
in
pkgs.runCommand "domain-ingress-test" {
  nativeBuildInputs = [ pkgs.python3 ];
  DOMAIN_BACKENDS = builtins.toJSON ports;
  STREAM_VALIDATOR = denied.systemd.services.stream-auth.serviceConfig.ExecStart;
  DOMAIN_CADDY = lib.getExe denied.services.caddy.package;
  DOMAIN_CONFIGS = builtins.toJSON (lib.mapAttrs (_: config:
    config.environment.etc."caddy/caddy_config".source
  ) { inherit denied allowed otherNetwork; });
} ''
  python3 ${./lib/domain-ingress.py}
  touch "$out"
''
