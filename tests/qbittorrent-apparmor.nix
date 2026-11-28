{ inputs, pkgs, ... }:
let
  probe = pkgs.runCommandCC "qbittorrent-apparmor-probe" { buildInputs = [ pkgs.libapparmor ]; } ''
    mkdir -p "$out/bin"
    $CC -Wall -Wextra -Werror ${./qbittorrent/apparmor_probe.c} -lapparmor -o "$out/bin/probe"
  '';
in
pkgs.testers.runNixOSTest {
  name = "qbittorrent-apparmor";
  nodes.machine = { lib, pkgs, ... }: {
    imports = [ inputs.self.modules.nixos.serve-torrenting ];
    serve.torrenting = {
      enable = true;
      downloadPath = "/srv/downloads";
      workspacePaths = [ "/srv/shared-workspace" ];
    };
    # Exercise the workload without depending on an external VPN endpoint.
    systemd.services.qbittorrent.wantedBy = lib.mkForce [ ];
    environment.systemPackages = [ pkgs.apparmor-utils probe ];
    systemd.tmpfiles.rules = [
      "d /srv/downloads 0770 qbittorrent qbittorrent -"
      "d /srv/shared-workspace 0755 root root -"
      "f /srv/shared-workspace/foreign-owned 0660 root qbittorrent - fixture"
      "f /srv/qbittorrent-forbidden 0666 root root - secret"
    ];
  };
  testScript = ''
    start_all()
    machine.wait_for_unit("apparmor.service")
    machine.succeed("test $(cat /sys/module/apparmor/parameters/enabled) = Y")
    machine.succeed("install -d -o qbittorrent -g qbittorrent /var/lib/qBittorrent")
    machine.succeed("runuser -u qbittorrent -- env HOME=/var/lib/qBittorrent XDG_CACHE_HOME=/var/lib/qBittorrent/.cache aa-exec -p serve-qbittorrent -- ${pkgs.qbittorrent-nox}/bin/qbittorrent-nox --version")
    machine.succeed("runuser -u qbittorrent -- ${probe}/bin/probe")
    machine.succeed("systemd-run --unit=qb-test -p User=qbittorrent -p AppArmorProfile=serve-qbittorrent -E HOME=/var/lib/qBittorrent -E XDG_CACHE_HOME=/var/lib/qBittorrent/.cache -- ${pkgs.qbittorrent-nox}/bin/qbittorrent-nox --profile=/var/lib/qBittorrent --webui-port=58080 --confirm-legal-notice --save-path=/srv/downloads")
    machine.wait_for_open_port(58080)
    machine.succeed("test \"$(cat /proc/$(systemctl show qb-test -p MainPID --value)/attr/current)\" = 'serve-qbittorrent (enforce)'")
  '';
}
