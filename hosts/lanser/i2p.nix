# Preserved I2P deployment; not imported by any host.
{ inputs, ports }:
{ config, lib, pkgs, ... }:
let
  secretPath = inputs.self.secrets.path;
  i2pdForwards = {
    i2pd-console = ports.i2pd-console;
    i2pd-sam = ports.i2pd-sam;
  };
in
{
  age.secrets.lanser-i2pd-wireguard-config = {
    file = secretPath "vpn_P2PCH1196.conf.age";
    mode = "0400";
  };

  vpnNamespaces.wgi2p = lib.mkIf config.services.i2pd.enable {
    enable = true;
    wireguardConfigFile = config.age.secrets.lanser-i2pd-wireguard-config.path;
    # Separate bridge subnets from wgp2p's default /24 and /64.
    bridgeAddress = "192.168.16.5";
    namespaceAddress = "192.168.16.1";
    bridgeAddressIPv6 = "fd93:9701:1d00:1::1";
    namespaceAddressIPv6 = "fd93:9701:1d00:1::2";
    vpn.allowedTCPPorts = [ ports.i2pd ];
    vpn.allowedUDPPorts = [ ports.i2pd ];
  };

  # SSH targets host loopback. Pass each listening socket to a proxy
  # inside wgi2p so neither API needs to listen on the bridge.
  systemd.sockets = lib.mkIf config.services.i2pd.enable (lib.mapAttrs (_: port: {
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "127.0.0.1:${toString port}" ];
  }) i2pdForwards);

  systemd.services = lib.mkMerge [
    (lib.mkIf config.services.i2pd.enable (lib.mapAttrs (_: port: {
      requires = [ "i2pd.service" ];
      after = [ "i2pd.service" ];
      vpnConfinement = {
        enable = true;
        vpnNamespace = "wgi2p";
      };
      serviceConfig = {
        DynamicUser = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_UNIX" ];
        ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 127.0.0.1:${toString port}";
      };
    }) i2pdForwards))
    {
      # Keep the console password out of the store and the forwarded journal.
      i2pd-console-password = {
        requiredBy = [ "i2pd.service" ];
        before = [ "i2pd.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          RuntimeDirectory = "i2pd-console";
          RuntimeDirectoryMode = "0700";
          UMask = "0077";
        };
        script = ''
          ${pkgs.openssl}/bin/openssl rand -hex 24 > /run/i2pd-console/password
        '';
      };
      i2pd = lib.mkIf config.services.i2pd.enable {
        after = [ "wgi2p-tunnel.service" ];
        vpnConfinement = {
          enable = true;
          vpnNamespace = "wgi2p";
        };
        serviceConfig = {
          LimitNOFILE = 4096;
          CapabilityBoundingSet = "";
          RestrictNamespaces = true;
          TemporaryFileSystem = [ "/mnt:ro" ];
        };
      };
    }
  ];

  services = {
    i2pd = {
      enable = true;
      # Use SIGTERM so switches don't wait up to ten minutes for transit tunnels.
      gracefulShutdown = false;
      settings = {
        port = ports.i2pd;
        bandwidth = 8192; # KiB/s, 8 MiB/s in each direction.
        share = 80;
        floodfill = false;
        upnp.enabled = false;
        certsdir = "${config.services.i2pd.package.src}/contrib/certificates";
        reseed.verify = true;

        # Forward these over SSH. SAM has no client authentication.
        sam = {
          enabled = true;
          address = "127.0.0.1";
          port = ports.i2pd-sam;
          portudp = ports.i2pd-sam-udp;
        };
        http = {
          enabled = true;
          address = "127.0.0.1";
          port = ports.i2pd-console;
          auth = true;
          pass._secret = "/run/i2pd-console/password";
        };
        httpproxy.enabled = false;
        socksproxy.enabled = false;
      };
    };
  };
}
