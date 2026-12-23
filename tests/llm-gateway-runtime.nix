{ inputs, pkgs, ... }:
pkgs.testers.runNixOSTest {
  name = "llm-gateway-runtime";
  nodes.machine = { pkgs, ... }: {
    imports = with inputs.self.modules.nixos; [ serve-caddy domain-0x04 ];
    virtualisation.memorySize = 2048;
    environment.systemPackages = [ pkgs.curl ];
    networking.hosts."127.0.0.1" = [ "gateway.test" "backend.test" ];
    serve.caddy.enable = true;
    services.caddy.globalConfig = ''
      local_certs
      skip_install_trust
    '';
    serve.llm-gateway = {
      enable = true;
      domain = "gateway.test";
      keysFile = "/run/fixture-keys.json";
      pollInterval = "1s";
      backends.fixture = {
        url = "http://backend.test:18089";
        maxConcurrent = 1;
      };
    };
    # Synthetic key material is generated inside the disposable guest.
    systemd.services.llm-gateway = {
      after = [ "fixture-keys.service" "fixture-backend.service" ];
      requires = [ "fixture-keys.service" ];
    };
    systemd.services.fixture-keys = {
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = ''
        umask 077
        echo '{"keys":[{"name":"test","token":"fixture-first-0123456789abcdef","models":["demo"]}]}' > /run/fixture-keys.json
      '';
    };
    systemd.services.fixture-backend = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        DynamicUser = true;
        ExecStart = "${pkgs.python3}/bin/python ${./lib/llm-backend.py}";
      };
    };
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("caddy.service")
    machine.wait_for_unit("llm-gateway.service", timeout=30)
    with subtest("the service is confined and the public route uses TLS"):
        pid = machine.succeed("systemctl show -p MainPID --value llm-gateway").strip()
        machine.succeed(f"test \"$(cat /proc/{pid}/attr/current)\" = 'serve-llm-gateway (enforce)'")
        machine.succeed("test \"$(systemctl show -p MemoryMax --value llm-gateway)\" = 1610612736")
        machine.succeed("ss -lnt | grep -F '127.0.0.1:8088'")
        machine.succeed("curl -fsS http://127.0.0.1:8088/healthz")
        ca = machine.succeed("find /var/lib/caddy -name root.crt -print -quit").strip()
        assert ca, "missing Caddy fixture CA"
        curl = f"curl -sS --max-time 5 --cacert {ca}"
        status = curl + " -o /dev/null -w '%{http_code}'"
        url = "https://gateway.test"
        assert machine.succeed(f"{status} {url}/healthz") == "404"
        assert machine.succeed(f"{status} {url}/v1/models") == "401"
    with subtest("the runtime credential enables discovery and inference"):
        auth = "-H 'Authorization: Bearer fixture-first-0123456789abcdef'"
        machine.wait_until_succeeds(f"{curl} -f {auth} {url}/v1/models | grep -F demo", timeout=20)
        machine.succeed(f"""{curl} -f {auth} --json '{{"model":"fixture/demo"}}' {url}/v1/responses | grep -F fixture-reply""")
    with subtest("restart reloads the credential"):
        machine.succeed("sed -i s/fixture-first/fixture-second/ /run/fixture-keys.json; systemctl restart llm-gateway")
        machine.wait_for_open_port(8088)
        assert machine.succeed(f"{status} {auth} {url}/v1/models") == "401"
        auth = auth.replace("fixture-first", "fixture-second")
        machine.succeed(f"{curl} -f {auth} {url}/v1/models | grep -F demo")
  '';
}
