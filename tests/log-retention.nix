{ inputs, pkgs, system, ... }:
let
  lib = inputs.nixpkgs.lib;
  logs = inputs.self.fleet.logging;
  collector = (lib.nixosSystem {
    inherit system;
    modules = [ inputs.self.modules.nixos.telemetry-server { telemetry-server.enable = true; } ];
  }).config;
in
assert collector.services.loki.configuration.limits_config.retention_period == "${toString (24 * logs.retentionDays)}h";
pkgs.testers.runNixOSTest {
  name = "log-retention";
  node.pkgsReadOnly = false;
  nodes.machine = { pkgs, ... }: {
    imports = [ inputs.self.modules.nixos.global-config ];
    environment.systemPackages = [ pkgs.python3 ];
  };
  testScript = ''
    import configparser

    def installed(unit, section):
        # cat-config lists drop-ins in precedence order. For scalar keys
        # the final assignment wins, including an explicit empty reset.
        parser = configparser.ConfigParser(strict=False, interpolation=None)
        parser.optionxform = lambda optionstr: optionstr
        parser.read_string(machine.succeed(f"systemd-analyze cat-config systemd/{unit}.conf"))
        return dict(parser[section])

    machine.start()
    machine.wait_for_unit("multi-user.target")
    with subtest("the installed journal policy has age, rotation, and size limits"):
        journal = installed("journald", "Journal")
        expected = {
            "SystemMaxUse": "${logs.journalMaxUse}",
            "RuntimeMaxUse": "${logs.runtimeJournalMaxUse}",
            "MaxRetentionSec": "${toString logs.retentionDays}day",
            "MaxFileSec": "${toString logs.journalRotationDays}day",
        }
        for key, value in expected.items():
            assert journal.get(key) == value, (key, journal.get(key), value)
    with subtest("a real crash records an event but leaves no memory image"):
        core = installed("coredump", "Coredump")
        assert core.get("Storage") == "none" and core.get("ProcessSizeMax") == "0", core
        machine.fail("systemd-run --unit=crash-fixture --wait --property=LimitCORE=infinity python -c 'import os; os.abort()'")
        machine.wait_until_succeeds("journalctl -b --no-pager | grep -E 'crash-fixture[.]service: Main process exited, code=(killed|dumped), status=6/ABRT'")
        machine.wait_until_succeeds("test -z \"$(systemctl list-units 'systemd-coredump@*.service' --state=running --no-legend)\"")
        machine.succeed("test -z \"$(ls -A /var/lib/systemd/coredump)\"")
  '';
}
