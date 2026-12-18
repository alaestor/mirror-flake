{ lan }:
{ config, lib, pkgs, ... }:
let
  nasInterface = "enp1s0d1";
  nasAddress = "192.168.2.100";
in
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
      ${nasInterface}.ipv4.addresses = [
        {
          address = nasAddress;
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

  # The LAN can be online before the direct NIC even appears. NFSv4 can
  # reuse the first connection's source address across all three mounts.
  nas.server = "192.168.2.200";
  fileSystems = lib.genAttrs config.nas.mountpoints (_: {
    options = [ "x-systemd.requires=nas-link-ready.service" ];
  });

  systemd.services.nas-link-ready = {
    description = "Wait for the direct route to the NAS";
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "30s";
    };
    path = [ pkgs.iproute2 ];
    script = ''
      until grep -qx 1 /sys/class/net/${nasInterface}/carrier 2>/dev/null &&
        ip -4 route get ${config.nas.server} | grep -Fq ' dev ${nasInterface} src ${nasAddress} '; do
        sleep 0.25
      done
    '';
  };
}
