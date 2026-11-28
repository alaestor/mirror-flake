{ inputs, pkgs, ... }:
let
  clientModule = { lib, ... }: {
    imports = with inputs.self.modules.nixos; [ nas user-environment ];
    nas.pocket = {
      enable = true;
      device = "server:/";
    };
    services.rpcbind.enable = lib.mkForce false;
  };
  client = (inputs.nixpkgs.lib.nixosSystem {
    modules = [ clientModule { nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system; } ];
  }).config;
in
pkgs.testers.runNixOSTest {
  name = "nfs-v4-client";
  nodes.server = {
    services.nfs.server = {
      enable = true;
      exports = "/srv/export *(rw,fsid=0,no_subtree_check)";
    };
    networking.firewall.allowedTCPPorts = [ 2049 ];
    systemd.tmpfiles.rules = [ "d /srv/export 0777 root root -" ];
    systemd.services.nfs-server.after = [ "systemd-tmpfiles-setup.service" ];
  };
  nodes.client = {
    imports = [ clientModule ];
    # The VM replaces ordinary fileSystems; carry the real NAS definition in.
    virtualisation.fileSystems."/mnt/Pocket" = client.fileSystems."/mnt/Pocket";
  };
  testScript = ''
    server.start()
    server.wait_for_unit("nfs-server.service")
    client.start()
    client.wait_for_unit("mnt-Pocket.mount")
    client.succeed("findmnt -n -o OPTIONS /mnt/Pocket | grep -w vers=4.2")
    client.succeed("! systemctl is-active rpcbind.service rpcbind.socket")
    client.succeed("test -z \"$(ss -H -lntu 'sport = :111')\"")
    client.succeed("echo mounted > /mnt/Pocket/probe")
    server.succeed("grep -Fx mounted /srv/export/probe")
    client.succeed("systemctl stop mnt-Pocket.mount; ! mountpoint -q /mnt/Pocket")
    client.succeed("systemctl start mnt-Pocket.mount; grep -Fx mounted /mnt/Pocket/probe")
  '';
}
