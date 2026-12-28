/**
  Fixed port assignments for concrete deployments. Local and remote ports
  live together; this table never opens a firewall or enables a service.
*/
{
  flake.fleet.ports = {
    shared = {
      # Protocol ports and ports that clients and servers must agree on.
      caddy-http = 80;
      caddy-https = 443;
      matrix-federation = 8448;
      jellyfin-https-alt = 44344;
      telemetry-metrics = 9100;
      telemetry-ingress = 3100;
      lm-studio = 1234;
      deepseek-web = 3080;
      agent-vm-guest-ssh = 22;
    };

    apc = {
      # Network-facing and firewall entries.
      ssh = 22;
      tailscale = 41641;
      nix-cache = 5000;
      soulseek = 2234;
      inference = 8080;

      # Loopback only.
      agent-vm-ssh = 2222;
      alloy-http = 12345;
      cups = 631;
      nix-cache-backend = 15000;
      node-exporter = 19100;
    };

    armatus = {
      # Network-facing, including SSH in the initrd.
      ssh = 22;
      ssh-initrd = 2222;
      tailscale = 41641;
      inference = 8080;

      # Loopback only.
      alloy-http = 12345;
      node-exporter = 19100;
    };

    lanser = {
      # Network-facing, externally advertised, or opened in the firewall.
      ssh = 22;
      ssh-initrd = 2222;
      tailscale = 41641;
      forgejo-ssh-public = 38502;
      grafana = 3030;
      stream-media = 8189; # WebRTC ICE over UDP and TCP
      i2pd = 27483; # NTCP2 over TCP and SSU2 over UDP

      # Local backends.
      alloy-http = 12345;
      dufs = 8087;
      forgejo = 3001;
      grafana-backend = 3031;
      headplane = 3000;
      headscale = 8092;
      i2pd-console = 7070;
      i2pd-sam = 7656;
      i2pd-sam-udp = 7655;
      jellyfin = 8096;
      llm-gateway = 8088;
      loki = 3101;
      matrix = 6167;
      stream = 8089;
      stream-signaling = 8889;
      stream-api = 9997;
      node-exporter = 19100;
      postgresql = 5432;
      prometheus = 9090;
      telemetry-ingress-backend = 13100;

      # VPN namespace listeners. The web ports are mapped back to the host; the
      # peer and DHT ports are inbound on the VPN interface.
      qbittorrent-peers = 16868;
      qbittorrent-web = 58080;
      bitmagnet-web = 3333;
      bitmagnet-dht = 3334;
    };

    bootstrap.ssh = 22;
    cryptid.ssh = 22;
    noblesse.ssh = 8022;
  };
}
