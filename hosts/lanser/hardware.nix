{ config, lib, modulesPath, ... }:
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  boot = {
    initrd.availableKernelModules = [
      "xhci_pci"
      "ahci"
      "nvme"
      "r8169"
      "usbhid"
      "usb_storage"
      "sd_mod"
    ];
    kernelModules = [
      "kvm-amd"
      "xt_policy"
      "exfat"
      "nfsv4"
    ];
    loader.grub = {
      enable = true;
      device = "nodev";
      efiSupport = true;
      efiInstallAsRemovable = true;
    };
  };

  standard-disk = {
    device = "/dev/disk/by-id/nvme-eui.6479a7750a302b58";
    esp-size = "1G";
    persistent-swap-size = "8G";
    impermanence = {
      enable = true;
      persist.directories = [
        "/var/lib"
        "/srv/jellymedia"
      ];
      persist.users.${config.hostIdentity.primaryUser}.directories = [
        ".ssh"
        ".local/share/atuin"
        ".local/state/nix-flake-shortcuts"
      ];
    };
  };

  hardware.enableRedistributableFirmware = true;
  hardware.cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
}
