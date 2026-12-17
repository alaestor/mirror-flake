{ inputs, pkgs, ... }:
let
  probe = pkgs.runCommandCC "qbittorrent-apparmor-probe" { buildInputs = [ pkgs.libapparmor ]; } ''
    mkdir -p "$out/bin"
    $CC -Wall -Wextra -Werror ${./qbittorrent/apparmor_probe.c} -lapparmor -o "$out/bin/probe"
  '';
  searchPlugin = pkgs.writeTextDir "fixture.py" ''
    # VERSION: 1.0
    with open("/proc/self/attr/current") as label:
        assert label.read().strip() == "serve-qbittorrent (enforce)"

    class fixture:
        url = "https://example.test"
        name = "Confinement fixture"
        supported_categories = {"all": "all"}

        def search(self, what, cat="all"):
            pass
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
    # Exercise the service's local sandbox without an external VPN endpoint.
    vpnNamespaces.wgp2p.wireguardConfigFile = "/run/unused.conf";
    systemd.services.wgp2p.wantedBy = lib.mkForce [ ];
    systemd.services.qbittorrent = {
      wantedBy = lib.mkForce [ ];
      vpnConfinement.enable = lib.mkForce false;
    };
    environment.systemPackages = [ pkgs.apparmor-utils pkgs.curl pkgs.jq probe ];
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
    # Permit only loopback API requests without credentials in the fixture.
    machine.succeed(r"""runuser -u qbittorrent -- sh -c 'printf "%s\n" "[Preferences]" "WebUI\LocalHostAuth=false" > /var/lib/qBittorrent/qBittorrent/config/qBittorrent.conf'""")
    # Plant a stale lockfile matching an unclean shutdown under hardened /proc.
    machine.succeed(r"""runuser -u qbittorrent -- sh -c 'printf "99999\n\n%s\n\n\n" "$(hostname)" > /var/lib/qBittorrent/qBittorrent/config/lockfile'""")
    machine.succeed("systemctl start qbittorrent.service")
    machine.wait_for_open_port(58080)
    machine.succeed("test \"$(cat /proc/$(systemctl show qbittorrent -p MainPID --value)/attr/current)\" = 'serve-qbittorrent (enforce)'")

    with subtest("the Web UI can install and list a plugin under AppArmor enforcement"):
        search_api = "http://127.0.0.1:58080/api/v2/search"
        machine.succeed(f"curl -fsS --data-urlencode sources=${searchPlugin}/fixture.py {search_api}/installPlugin")
        machine.succeed(f"curl -fsS {search_api}/plugins | jq -e 'any(.[]; .name == \"fixture\")'")
  '';
}
