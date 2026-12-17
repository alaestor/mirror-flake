{ inputs, pkgs, ... }:
let
  mpv = inputs.self.wrappers.mpv.wrap { inherit pkgs; };
  probe = pkgs.runCommandCC "desktop-mpv-apparmor-probe" { buildInputs = [ pkgs.libapparmor ]; } ''
    mkdir -p "$out/bin"
    $CC -Wall -Wextra -Werror ${./desktop-mpv/apparmor_probe.c} -lapparmor -o "$out/bin/probe"
  '';
in
pkgs.testers.runNixOSTest {
  name = "desktop-mpv-apparmor";
  nodes.machine = { pkgs, ... }: {
    imports = [
      inputs.self.lib.hostIdentityModule
      inputs.self.modules.nixos.mpv
    ];
    hostIdentity.primaryUser = "user";
    security.apparmor.enable = true;
    security.apparmor.desktopProfiles.mpv.mediaRoots = [ "/mnt/Vault" ];
    users.users.user = {
      isNormalUser = true;
      home = "/home/user";
      createHome = true;
    };
    environment.systemPackages = [ mpv probe pkgs.apparmor-parser ];
    systemd.tmpfiles.rules = [
      "d /dev/dri 0755 root root -"
      "d /home/user/.ssh 0700 user users -"
      "f /home/user/.ssh/fixture 0644 user users - private"
      "d /home/user/.cache 0700 user users -"
      "d /home/user/.cache/mpv 0700 user users -"
      "d /home/user/Pictures 0700 user users -"
      "d /home/user/Pictures/mpv 0700 user users -"
      "f /home/user/video 0644 user users - media"
      "d /mnt/Vault 0755 root root -"
      "f /mnt/Vault/fixture 0644 root root - media"
      "d /mnt/Services 0755 root root -"
      "f /mnt/Services/fixture 0644 root root - unshared"
    ];
  };
  testScript = ''
    start_all()
    machine.wait_for_unit("apparmor.service")
    machine.succeed("runuser -u user -- ${probe}/bin/probe")
    machine.succeed("systemd-run --unit=desktop-mpv-test -p User=user -- ${mpv}/bin/mpv --no-config --vo=null --ao=null --idle")
    machine.wait_for_unit("desktop-mpv-test.service")
    machine.succeed("test \"$(cat /proc/$(systemctl show desktop-mpv-test -p MainPID --value)/attr/current)\" = 'desktop-mpv (enforce)'")
    machine.succeed("systemctl stop desktop-mpv-test")
  '';
}
