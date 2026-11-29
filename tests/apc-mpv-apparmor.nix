{ inputs, pkgs, ... }:
let
  mpv = inputs.self.wrappers.mpv.wrap { inherit pkgs; };
  probe = pkgs.runCommandCC "apc-mpv-apparmor-probe" { buildInputs = [ pkgs.libapparmor ]; } ''
    mkdir -p "$out/bin"
    $CC -Wall -Wextra -Werror ${./apc-mpv/apparmor_probe.c} -lapparmor -o "$out/bin/probe"
  '';
in
pkgs.testers.runNixOSTest {
  name = "apc-mpv-apparmor";
  nodes.machine = { pkgs, ... }: {
    imports = [
      (import ../hosts/apc/apparmor.nix { inherit inputs; })
      ({ lib, ... }: {
        options.nas.mountpoints = lib.mkOption { type = lib.types.listOf lib.types.str; };
        config.nas.mountpoints = [ "/mnt/Vault" ];
      })
    ];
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
    machine.succeed("systemd-run --unit=apc-mpv-test -p User=user -- ${mpv}/bin/mpv --no-config --vo=null --ao=null --idle")
    machine.wait_for_unit("apc-mpv-test.service")
    machine.succeed("test \"$(cat /proc/$(systemctl show apc-mpv-test -p MainPID --value)/attr/current)\" = 'apc-mpv (enforce)'")
    machine.succeed("systemctl stop apc-mpv-test")
  '';
}
