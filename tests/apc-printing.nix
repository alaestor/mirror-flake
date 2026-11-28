{ inputs, pkgs, ... }:
let
  port = inputs.self.fleet.ports.apc.cups;
in
pkgs.testers.runNixOSTest {
  name = "apc-printing";
  nodes.machine = { pkgs, ... }: {
    imports = [
      inputs.self.modules.nixos.printer-brother-hl-l2320d
      (import "${inputs.self}/hosts/apc/printing.nix" { inherit port; })
    ];
    users.users.fixture.isNormalUser = true;
    environment.systemPackages = [ pkgs.curl pkgs.cups ];
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("cups.socket")
    machine.wait_until_succeeds("curl -fsS http://127.0.0.1:${toString port}/printers/pdf -o /dev/null")
    machine.succeed("lpstat -v HL-L2320D-series | grep -F 'usb://Brother/'")
    machine.succeed("systemctl show cups -p IPAddressDeny --value | grep -F 0.0.0.0/0")
    machine.succeed("runuser -u fixture -- mkdir /home/fixture/Downloads")
    machine.succeed("echo 'Local print fixture' | runuser -u fixture -- lp -d pdf -t local-print")
    machine.wait_until_succeeds("find /home/fixture/Downloads -type f -name '*.pdf' -user fixture -exec grep -la '^%PDF-' {} + | grep -q .")
  '';
}
