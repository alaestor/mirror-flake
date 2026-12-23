{
  # Remote unlock uses wired Ethernet before NetworkManager takes over.
  boot.initrd.systemd.network.networks."10-lan" = {
    matchConfig.Name = "enp0s31f6";
    networkConfig.DHCP = "ipv4";
  };

  networking.networkmanager.enable = true;
}
