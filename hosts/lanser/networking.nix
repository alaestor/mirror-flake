{ lan }:
{ lib, ... }:
{
  # Remote unlock only needs the wired LAN. Don't bring up the NAS link in stage 1.
  boot.initrd.systemd.network.networks = lib.mkForce {
    "10-lan" = {
      matchConfig.Name = "enp4s0";
      networkConfig.DHCP = "ipv4";
    };
  };

  networking = {
    useDHCP = false;
    wireless.enable = false;
    interfaces = {
      enp4s0.useDHCP = true;
      enp1s0 = { };
      # Dedicated, direct-attach point-to-point link to the NAS
      # (192.168.2.200 below and in system.nix) — not the general LAN
      # `lan.cidr` covers, so it stays a local fact rather than a fleet one.
      enp1s0d1.ipv4.addresses = [
        {
          address = "192.168.2.100";
          prefixLength = 23;
        }
      ];
    };
    defaultGateway = {
      address = lan.gateway;
      interface = "enp4s0";
    };
    firewall.checkReversePath = false;
  };
}
