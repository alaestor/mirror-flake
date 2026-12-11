{ inputs, lan, ports, tailnet }:
{ config, lib, ... }:
{
  age.secrets.apc-wireguard-private-key = {
    file = inputs.self.secrets.path "vpn_APC-GT-18_key.age";
    mode = "0400";
  };

  networking = {
    domain = tailnet.dnsSuffix;
    networkmanager.enable = true;
    useDHCP = false;
    interfaces = {
      enp34s0.useDHCP = true;
      enp42s0 = { };
    };
    defaultGateway = {
      address = lan.gateway;
      interface = "enp34s0";
    };
    wg-quick.interfaces.wg0 = {
      table = "100";
      address = [ "10.2.0.2/32" ];
      privateKeyFile = config.age.secrets.apc-wireguard-private-key.path;
      postUp = ''
        ip rule add from 10.2.0.2/32 table 100
        ip rule add to 89.238.174.2 lookup main priority 100
      '';
      preDown = ''
        ip rule del from 10.2.0.2/32 table 100
        ip rule del to 89.238.174.2 lookup main priority 100
      '';
      peers = [
        {
          publicKey = "UBnjj4fW9ZR7bGnxN7JOD9G9AOwkYWl2gADZRHljEHI=";
          allowedIPs = [
            "0.0.0.0/0"
          ];
          endpoint = "89.238.174.2:51820";
          persistentKeepalive = 25;
        }
      ];
    };
    hosts = {
      "${lan.gateway}" = [ "router.lan" ];
    };
    firewall = {
      enable = lib.mkForce true;
      allowPing = false;
      allowedTCPPorts = [ ports.soulseek ];
      # `agent-vm.forwardPorts` binds the agent VM's web UI on every address
      # so it can be reached from a phone; admitting it here and nowhere else
      # is what confines that to the tailnet. Anything behind this port is an
      # agent session running without approval prompts, so it must never move
      # up into `allowedTCPPorts`. Local inference (`ports.inference`) is
      # similarly admitted only on `tailscale0` for `lanser`'s LLM gateway.
      interfaces."tailscale0".allowedTCPPorts = [
        inputs.self.lib.agents.webPorts.deepseek
        ports.inference
      ] ++ lib.optional (config.systemd.sockets ? nix-cache-proxy) config.serve.nix-cache.port;
    };
  };
}
