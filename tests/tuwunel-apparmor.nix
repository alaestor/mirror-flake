{ inputs, pkgs, ... }:
let
  probe = pkgs.runCommandCC "tuwunel-apparmor-probe" { buildInputs = [ pkgs.libapparmor ]; } ''
    mkdir -p "$out/bin"
    $CC -Wall -Wextra -Werror ${./tuwunel/apparmor_probe.c} -lapparmor -o "$out/bin/probe"
  '';
in
pkgs.testers.runNixOSTest {
  name = "tuwunel-apparmor";
  nodes.machine = { pkgs, ... }: {
    imports = [ inputs.self.modules.nixos.serve-matrix ];
    serve.matrix = {
      enable = true;
      serverName = "matrix.test";
    };
    environment.systemPackages = [ pkgs.apparmor-parser pkgs.curl probe ];
    systemd.tmpfiles.rules = [ "f /srv/tuwunel-forbidden 0666 root root - private" ];
  };
  testScript = ''
    start_all()
    machine.wait_for_unit("apparmor.service")
    machine.wait_for_unit("tuwunel.service", timeout=90)
    machine.wait_until_succeeds("curl -fsS http://127.0.0.1:6167/_matrix/client/versions > /dev/null")
    machine.succeed("test \"$(cat /proc/$(systemctl show tuwunel -p MainPID --value)/attr/current)\" = 'serve-tuwunel (enforce)'")
    machine.succeed("${probe}/bin/probe")

    with subtest("missing AppArmor profile prevents startup"):
        machine.succeed("systemctl stop tuwunel; apparmor_parser -R /etc/apparmor.d/serve-tuwunel")
        machine.fail("systemctl start tuwunel")
        machine.succeed("test $(systemctl show tuwunel -p MainPID --value) = 0")
  '';
}
