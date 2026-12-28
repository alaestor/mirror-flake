{ inputs, pkgs, ... }:
let
  token = "0123456789abcdef0123456789abcdef";
  keys = builtins.toJSON { keys.test = builtins.hashString "sha512" token; };
in
pkgs.testers.runNixOSTest {
  name = "stream-vm";
  nodes.machine = { lib, ... }: {
    imports = with inputs.self.modules.nixos; [ serve-caddy domain-remotehost ];
    virtualisation = { memorySize = 4096; cores = 4; };
    networking.hosts."127.0.0.1" = [ "stream.shota.zip" "shota.zip" ];
    environment.systemPackages = [ pkgs.nodejs pkgs.procps pkgs.curl ];
    fonts.packages = [ pkgs.dejavu_fonts ];
    # Exercise the production route without contacting public DNS or a CA.
    serve.caddy.enable = true;
    services.caddy = {
      globalConfig = ''
        local_certs
        skip_install_trust
      '';
      virtualHosts."shota.zip".extraConfig = ''respond "other application"'';
    };
    serve.stream = {
      enable = true;
      port = 18089;
      signalingPort = 18889;
      apiPort = 19997;
      mediaPort = 18189;
      keysFile = "/run/test-keys";
    };
    systemd.services.test-keys = {
      requiredBy = [ "stream.service" ];
      before = [ "stream.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = ''
        umask 077
        echo '${keys}' > /run/test-keys
      '';
    };
    # Exercise bursty video without raising the default for every socket.
    boot.kernel.sysctl."net.core.wmem_default" = lib.mkForce 212992;
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("stream.service")
    machine.wait_for_unit("caddy.service")
    machine.wait_until_succeeds("curl -kfsS https://stream.shota.zip/stream/ >/dev/null")
    machine.succeed("test $(sysctl -n net.core.wmem_default) = 212992")
    machine.succeed("mkdir /tmp/stream-test")
    print(machine.succeed(
        "cd /tmp/stream-test && "
        "NODE_EXTRA_CA_CERTS=$(find /var/lib/caddy -name root.crt -print -quit) "
        "TEST_VM=1 TEST_TOKEN=${token} CHROME=${pkgs.chromium}/bin/chromium "
        "timeout 170 node ${./lib/stream-runtime.mjs}", timeout=180
    ))
  '';
}
