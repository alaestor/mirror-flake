{ inputs, pkgs, ... }:
pkgs.testers.runNixOSTest {
  name = "bitmagnet";
  nodes.machine = { lib, ... }: {
    imports = [ inputs.self.modules.nixos.serve-bitmagnet ];
    serve.bitmagnet.enable = true;

    # Real network namespace and kill switch, no external peer.
    vpnNamespaces.wgp2p.wireguardConfigFile = "/etc/wg-test.conf";
    environment.etc."wg-test.conf" = {
      mode = "0600";
      text = ''
        [Interface]
        Address = 192.0.2.2/24
        DNS = 192.0.2.1
      '';
    };

    # The port selects the socket filename even with TCP disabled.
    services.postgresql.settings = {
      port = 15432;
      listen_addresses = lib.mkForce "";
    };
    virtualisation.memorySize = 2048;
  };

  testScript = ''
    machine.start()
    machine.wait_for_unit("bitmagnet.service")
    machine.wait_until_succeeds("ip netns exec wgp2p curl -fsS http://127.0.0.1:3333/status", timeout=45)
    pid = machine.succeed("systemctl show -p MainPID --value bitmagnet").strip()
    machine.succeed(f"grep -Fx 'serve-bitmagnet (enforce)' /proc/{pid}/attr/current")
    machine.succeed(f"test /proc/{pid}/ns/net -ef /run/netns/wgp2p")
    machine.succeed("""
      runuser -u postgres -- psql -p 15432 -Atc "
        SELECT EXISTS (SELECT FROM pg_stat_activity
          WHERE datname = 'bitmagnet' AND usename = 'bitmagnet' AND client_port = -1)
      " | grep -Fx t
    """)
    machine.fail("journalctl -k -b | grep 'apparmor=\"DENIED\".*profile=\"serve-bitmagnet\"'")
    # Another local account cannot claim the daemon's database identity.
    code, output = machine.execute("runuser -u nobody -- psql -p 15432 -U bitmagnet -c 'SELECT 1' 2>&1")
    assert code != 0 and "Peer authentication failed" in output, output
  '';
}
