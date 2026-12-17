{ inputs, pkgs, ... }:
let
  jellium = inputs.alpkgs.packages.${pkgs.stdenv.hostPlatform.system}.jellium-desktop;
  probe = pkgs.runCommandCC "desktop-jellium-apparmor-probe" { buildInputs = [ pkgs.libapparmor ]; } ''
    mkdir -p "$out/bin"
    $CC -Wall -Wextra -Werror ${./desktop-jellium/apparmor_probe.c} -lapparmor -o "$out/bin/probe"
  '';
in
pkgs.testers.runNixOSTest {
  name = "desktop-jellium-apparmor";
  nodes.machine = { pkgs, ... }: {
    imports = [
      inputs.self.lib.hostIdentityModule
      inputs.self.modules.nixos.jellium-desktop
    ];
    hostIdentity.primaryUser = "user";
    security.apparmor.enable = true;
    users.users.user = {
      isNormalUser = true;
      home = "/home/user";
      createHome = true;
    };
    environment.systemPackages = [ jellium probe pkgs.xorg-server ];
    virtualisation.memorySize = 3072;
    systemd.tmpfiles.rules = [
      "d /home/user/.config 0700 user users -"
      "d /home/user/.config/jellium-desktop 0700 user users -"
      "d /home/user/.cache 0700 user users -"
      "d /home/user/.cache/jellium-desktop 0700 user users -"
      "d /home/user/.local 0700 user users -"
      "d /home/user/.local/share 0700 user users -"
      "d /home/user/.local/share/jellium-desktop 0700 user users -"
      "f /home/user/secret 0644 user users - private"
    ];
  };
  testScript = ''
    start_all()
    machine.wait_for_unit("apparmor.service")
    machine.succeed("runuser -u user -- ${probe}/bin/probe")
    machine.succeed("systemd-run --unit=desktop-xvfb -- ${pkgs.xorg-server}/bin/Xvfb :99 -screen 0 1280x720x24 -nolisten tcp -ac")
    machine.wait_until_succeeds("test -S /tmp/.X11-unix/X99")
    machine.succeed("install -d -m 0700 -o user -g users /run/user/1000")
    machine.succeed("systemd-run --unit=desktop-jellium-test -p User=user -E HOME=/home/user -E XDG_RUNTIME_DIR=/run/user/1000 -E DISPLAY=:99 -E LIBGL_ALWAYS_SOFTWARE=1 -- ${jellium}/bin/jellium-desktop")
    machine.wait_for_unit("desktop-jellium-test.service", timeout=90)
    machine.succeed("test \"$(cat /proc/$(systemctl show desktop-jellium-test -p MainPID --value)/attr/current)\" = 'desktop-jellium-desktop (enforce)'")
    # The client queries X11 before requesting a GPU that Xvfb cannot supply.
    # Require that specific stopping point, not just a failed process.
    machine.wait_until_succeeds("journalctl -u desktop-jellium-test -o cat | grep -F 'GPU device: no usable adapter available'", timeout=30)
    machine.succeed("journalctl -u desktop-jellium-test -o cat | grep -F 'Display backend: x11'")
    machine.wait_until_succeeds("test $(systemctl show desktop-jellium-test -p Result --value) = exit-code", timeout=10)
    machine.succeed("test $(systemctl show desktop-jellium-test -p ExecMainStatus --value) = 1")
  '';
}
