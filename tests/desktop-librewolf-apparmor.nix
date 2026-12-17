{ inputs, pkgs, ... }:
let
  probe = pkgs.runCommandCC "desktop-librewolf-apparmor-probe" { buildInputs = [ pkgs.libapparmor ]; } ''
    mkdir -p "$out/bin"
    $CC -Wall -Wextra -Werror ${./desktop-librewolf/apparmor_probe.c} -lapparmor -o "$out/bin/probe"
  '';
in
pkgs.testers.runNixOSTest {
  name = "desktop-librewolf-apparmor";
  nodes.machine = { pkgs, ... }: {
    imports = [
      inputs.self.lib.hostIdentityModule
      inputs.self.modules.nixos.librewolf
    ];
    hostIdentity.primaryUser = "user";
    security.apparmor.enable = true;
    security.apparmor.desktopProfiles.librewolf.scratchDirectory = "/home/user/tmp";
    users.users.user = {
      isNormalUser = true;
      home = "/home/user";
      createHome = true;
    };
    environment.systemPackages = [ pkgs.librewolf probe ];
    virtualisation.memorySize = 2048;
    systemd.tmpfiles.rules = [
      "d /home/user/.librewolf 0700 user users -"
      "d /home/user/.cache 0700 user users -"
      "d /home/user/.cache/librewolf 0700 user users -"
      "d /home/user/.config 0700 user users -"
      "d /home/user/.config/librewolf 0700 user users -"
      "d /home/user/Downloads 0700 user users -"
      "d /home/user/tmp 0700 user users -"
      "f /home/user/secret 0644 user users - private"
    ];
  };
  testScript = ''
    start_all()
    machine.wait_for_unit("apparmor.service")
    machine.succeed("runuser -u user -- ${probe}/bin/probe")
    machine.succeed("systemd-run --unit=desktop-librewolf-test -p User=user -E HOME=/home/user -- ${pkgs.librewolf}/bin/librewolf --headless --no-remote --profile /home/user/.librewolf/test about:blank")
    machine.wait_for_unit("desktop-librewolf-test.service", timeout=90)
    machine.succeed("test \"$(cat /proc/$(systemctl show desktop-librewolf-test -p MainPID --value)/attr/current)\" = 'desktop-librewolf (enforce)'")
    machine.succeed("systemctl stop desktop-librewolf-test")
    machine.succeed("install -d -o user -g users /home/user/.librewolf/render")
    machine.succeed("runuser -u user -- env HOME=/home/user ${pkgs.librewolf}/bin/librewolf --headless --no-remote --profile /home/user/.librewolf/render --window-size 320,240 --screenshot /home/user/Downloads/render.png 'data:text/html,<html><body>ok</body></html>'")
    machine.succeed("test -s /home/user/Downloads/render.png")
  '';
}
