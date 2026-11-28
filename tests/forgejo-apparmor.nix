{ inputs, pkgs, ... }:
let
  lib = inputs.nixpkgs.lib;
  probe = pkgs.runCommandCC "forgejo-apparmor-probe" { buildInputs = [ pkgs.libapparmor ]; } ''
    mkdir -p "$out/bin"
    $CC -Wall -Wextra -Werror ${./forgejo/apparmor_probe.c} -lapparmor -o "$out/bin/probe"
  '';
in
pkgs.testers.runNixOSTest {
  name = "forgejo-apparmor";
  nodes.machine = { lib, pkgs, ... }: {
    imports = [ inputs.self.modules.nixos.serve-forgejo ];
    serve.forgejo = {
      enable = true;
      domain = "git.example.test";
      dataRoot = "/srv/forgejo-data";
    };
    services.forgejo.settings.server.ROOT_URL = lib.mkForce "http://127.0.0.1:3000/";
    services.openssh = {
      enable = true;
      settings.PasswordAuthentication = false;
      extraConfig = ''
        Match User forgejo
          AuthorizedKeysFile none
          AuthorizedKeysCommand /etc/ssh/authorized_keys_command_forgejo
          AuthorizedKeysCommandUser root
        Match all
      '';
    };
    # Match the NAS-backed authorized-key workaround owned by Lanser.
    environment.etc."ssh/authorized_keys_command_forgejo" = {
      mode = "0755";
      text = ''
        #!/bin/sh
        ${pkgs.gnugrep}/bin/grep -Fxq 'serve-forgejo-ssh (enforce)' /sys/kernel/security/apparmor/profiles || exit 1
        exec ${pkgs.coreutils}/bin/cat /srv/forgejo-data/state/.ssh/authorized_keys
      '';
    };
    environment.systemPackages = [ pkgs.apparmor-parser pkgs.curl probe pkgs.git pkgs.git-lfs pkgs.jq pkgs.openssh ];
    systemd.tmpfiles.rules = [
      "d /srv/forgejo-data 0755 forgejo forgejo -"
      "f /srv/forgejo-forbidden 0666 root root - private"
    ];
    virtualisation.memorySize = 2048;
  };
  testScript = ''
    start_all()
    machine.wait_for_unit("apparmor.service")
    machine.wait_for_unit("forgejo.service", timeout=120)
    machine.wait_for_unit("sshd.service")
    machine.wait_until_succeeds("curl -fsS http://127.0.0.1:3000/api/v1/version")
    machine.succeed("test \"$(cat /proc/$(systemctl show forgejo -p MainPID --value)/attr/current)\" = 'serve-forgejo (enforce)'")
    machine.succeed("runuser -u forgejo -- ${probe}/bin/probe")

    with subtest("HTTP Git, generated hooks, and LFS round trip"):
        machine.succeed("runuser -u forgejo -- env FORGEJO_WORK_DIR=/srv/forgejo-data/state FORGEJO_CUSTOM=/srv/forgejo-data/state/custom ${lib.getExe pkgs.forgejo-lts} admin user create --username fixture --password fixture-password --email fixture@example.test --must-change-password=false")
        machine.succeed("bash ${./forgejo/http-workflow.sh}")

    with subtest("OpenSSH forced command supports clone and push"):
        machine.succeed("bash ${./forgejo/ssh-workflow.sh}")

    with subtest("workflows produce no unexpected AppArmor denials"):
        audit = machine.succeed("journalctl -k -o cat")
        unexpected = [
            line for line in audit.splitlines()
            if 'apparmor="DENIED"' in line
            and ('profile="serve-forgejo"' in line or 'profile="serve-forgejo-ssh"' in line)
            and '/srv/forgejo-forbidden' not in line
        ]
        assert not unexpected, "Unexpected Forgejo AppArmor denials: " + "\n".join(unexpected)

    with subtest("missing SSH profile rejects existing keys"):
        machine.succeed("apparmor_parser -R /etc/apparmor.d/serve-forgejo-ssh")
        machine.fail("ssh -i /tmp/forgejo-ssh-key -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes forgejo@127.0.0.1 'git-upload-pack fixture/workflow.git'")

    with subtest("missing AppArmor profile prevents startup"):
        machine.succeed("systemctl stop forgejo; apparmor_parser -R /etc/apparmor.d/serve-forgejo")
        machine.execute("systemctl start forgejo")
        machine.wait_until_succeeds("journalctl -u forgejo -b -o cat | grep -F 'Failed at step APPARMOR'")
        machine.succeed("test $(systemctl show forgejo -p MainPID --value) = 0")
  '';
}
