{ port }:
{
  services.printing.listenAddresses = [ "localhost:${toString port}" ];

  # This host prints to USB and to a local PDF queue, not to network printers.
  systemd.services.cups.serviceConfig = {
    IPAddressDeny = "any";
    IPAddressAllow = "localhost";
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    # USB needs the real device tree. The PDF queue needs the setuid wrapper
    # and writes to the job owner's Downloads directory.
  };
}
