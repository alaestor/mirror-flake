{ inputs, pkgs, ... }:
let
  # Replace only key admission. Never decrypt or use the personal signing key.
  cacheModule = (import "${inputs.self}/modules/serve/services/nix-cache.nix" {
    inherit inputs;
    self = inputs.self // {
      secrets = inputs.self.secrets // {
        nixStoreSigning = _: { exists = true; subpath = "disposable-key"; };
      };
    };
  }).flake.modules.nixos.serve-nix-cache;
  payload = pkgs.writeText "cache-disposable-payload" "signed fixture bytes\n";
  probe = pkgs.writeShellScript "cache-sandbox-probe" ''
    set -eu
    test -r ${payload}
    test ! -r /home/fixture/sentinel
    test ! -r /mnt/fixture/sentinel
    test ! -r /media/fixture/sentinel
    test ! -e /dev/input
    test -e /dev/null
    test "$(id -u)" != 0
    grep -Eq '^CapEff:[[:space:]]+0000000000000000$' /proc/self/status
    grep -Eq '^CapBnd:[[:space:]]+0000000000000000$' /proc/self/status
    grep -Eq '^NoNewPrivs:[[:space:]]+1$' /proc/self/status
    if touch /run/cache-forbidden 2>/dev/null; then exit 1; fi
    if touch /etc/cache-forbidden 2>/dev/null; then exit 1; fi
    touch /tmp/cache-private-positive
  '';
in
pkgs.testers.runNixOSTest {
  name = "nix-cache";
  nodes = {
    server = { lib, pkgs, ... }: {
      imports = [ cacheModule ];
      options.hostIdentity = lib.mkOption { type = lib.types.attrs; };
      config = {
        virtualisation.vlans = [ 1 2 ];
        # Deliberately leave the firewall off: the socket itself must reject LAN access.
        networking.firewall.enable = false;
        hostIdentity = { name = "fixture"; primaryUser = "fixture"; };
        users.users.fixture.isNormalUser = true;
        nix-store-signing.enable = lib.mkForce false;
        serve.nix-cache = { enable = true; authority = "cache.example.test"; privateInterface = "eth1"; };
        services.nix-serve.secretKeyFile = lib.mkForce "/run/cache-secret";
        systemd.services.nix-serve.wantedBy = lib.mkForce [ ];
        systemd.services.nix-serve.serviceConfig.ExecStartPost = probe;
        system.extraDependencies = [ payload ];
        environment.systemPackages = [ pkgs.curl ];
        systemd.tmpfiles.rules = [
          "d /home/fixture 0755 root root -"
          "f /home/fixture/sentinel 0644 root root - forbidden"
          "d /mnt/fixture 0755 root root -"
          "f /mnt/fixture/sentinel 0644 root root - forbidden"
        ];
      };
    };
    client = { pkgs, ... }: {
      virtualisation.vlans = [ 1 ];
      environment.systemPackages = [ pkgs.curl ];
      nix.settings.experimental-features = [ "nix-command" ];
      nix.settings.substituters = pkgs.lib.mkForce [ ];
    };
    outsider = { pkgs, ... }: {
      virtualisation.vlans = [ 2 ];
      environment.systemPackages = [ pkgs.curl ];
    };
  };
  testScript = ''
    import json

    start_all()
    server.wait_for_unit("multi-user.target")
    client.wait_for_unit("multi-user.target")
    server.succeed("nix-store --generate-binary-cache-key cache.example.test /run/cache-secret /tmp/cache-public; chmod 600 /run/cache-secret")
    server.succeed("test -d /media && systemctl start nix-serve")
    client.wait_until_succeeds("curl --fail --max-time 5 http://server:5000/nix-cache-info")
    with subtest("the cache is reachable only through the selected device or local backend"):
        server.succeed("curl --fail --max-time 5 http://127.0.0.1:15000/nix-cache-info")
        lan_ip = json.loads(server.succeed("ip -j -4 addr show eth2"))[0]["addr_info"][0]["local"]
        outsider.wait_until_succeeds(f"ping -c1 -W1 {lan_ip}")
        outsider.fail(f"curl --max-time 3 http://{lan_ip}:5000/nix-cache-info")
        outsider.fail(f"curl --max-time 3 http://{lan_ip}:15000/nix-cache-info")
        client.fail("curl --max-time 3 http://server:15000/nix-cache-info")
    with subtest("the production sandbox passes allowed and denied access probes"):
        server.succeed("test ! -e /tmp/cache-private-positive")
        server.succeed("test ! -e /run/cache-forbidden")
    with subtest("files and mounts added under /media stay hidden from the running cache"):
        as_cache = (
            'nsenter -t "$(systemctl show -p MainPID --value nix-serve)" -m '
            '-G "$(id -g nix-serve)" -S "$(id -u nix-serve)" -- '
        )
        server.succeed(as_cache + "test -r ${payload}")
        server.succeed("mkdir /media/fixture && install -m 0644 /dev/null /media/fixture/sentinel")
        server.succeed(as_cache + "test ! -r /media/fixture/sentinel")
        server.succeed(
            "mount -t tmpfs -o mode=0755 tmpfs /media/fixture && "
            "install -m 0644 /dev/null /media/fixture/sentinel"
        )
        server.succeed(as_cache + "test ! -r /media/fixture/sentinel")
        server.succeed(
            "umount /media/fixture && mount -t tmpfs -o mode=0755 tmpfs /media && "
            "install -m 0644 /dev/null /media/sentinel"
        )
        server.succeed(as_cache + "test ! -r /media/sentinel")
        server.succeed("umount /media")
    with subtest("real substitutions require the disposable trusted signature"):
        client.fail("nix path-info ${payload}")
        client.fail("nix copy --from http://server:5000 --option trusted-public-keys \"\" ${payload}")
        public_key = server.succeed("cat /tmp/cache-public").strip()
        client.succeed(f"nix copy --from http://server:5000 --option trusted-public-keys '{public_key}' ${payload}")
        client.succeed("nix store verify --sigs-needed 1 --option trusted-public-keys '" + public_key + "' ${payload}")
        assert client.succeed("cat ${payload}") == "signed fixture bytes\n"
  '';
}
