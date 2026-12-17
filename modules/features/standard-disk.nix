/**
  GPT, EFI and LUKS with separate Btrfs root, Nix and optional persist and swap
  subvolumes. With impermanence enabled, each boot atomically exchanges root
  with an empty subvolume before sysroot.mount. Retired roots include nested
  subvolumes but not other mounts. They are recovery archives, not backups or
  bootable rollbacks. Disabling this feature also removes the persist mount.

  To recover a file, stop prune-roots.timer and prune-roots.service, then mount
  the top level read-only under a private directory:

  ```bash
  sudo mkdir -p -m700 /run/recovery
  sudo mkdir /run/recovery/top
  sudo mount -t btrfs -o ro,subvolid=5 /dev/mapper/crypted /run/recovery/top
  sudo ls /run/recovery/top/old_roots
  # Copy the required files, then:
  sudo umount /run/recovery/top
  sudo systemctl start prune-roots.timer
  ```

  Names are pending-ID until the first synchronized sweep, then UNIXTIME-ID.
  Legacy archives need manual review. Monitor Btrfs data and metadata space;
  if rotation cannot allocate a new root, free space from rescue media.
*/
{lib, inputs, self, ...}:
let
  module-name = "standard-disk";
in with lib;
{
  nucleus.inputs = {
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    impermanence = {
      url = "github:nix-community/impermanence";
      # inputs for development; not needed for module
      inputs.nixpkgs.follows = "";
      inputs.home-manager.follows = "";
    };
  };

  # I don't need to run disko stand-alone, so for now I'll keep things simple and tightly coupled.
  # The alternative would be to use the flake-parts disko module (flake.diskoConfigurations)
  flake.modules.nixos."${module-name}" =
    { config, pkgs, ... }:
    let
      cfg = config.${module-name};
      imp = cfg.impermanence;
      retention = imp.old-roots-retention-days;
      rootTools = with pkgs; [ btrfs-progs coreutils util-linux ];
      roots = action: ''
        set -- ${action} ${escapeShellArg "/dev/mapper/${cfg.luks-name}"} ${if retention == null then "null" else toString retention}
        ${self.data.read "features/standard-disk/roots.sh"}
      '';
    in
  {
    options."${module-name}" = {

      device = mkOption {
        type = types.path;
        default = "/dev/nvme0n1";
        description = "The primary boot drive to partition";
      };

      esp-size = mkOption {
        type = types.str;
        default = "512M";
        description = "The size of the EFI System Partition.";
      };

      luks-name = mkOption {
        type = types.str;
        default = "crypted";
        description = "The name of the LUKS encrypted device.";
      };

      luks-setup-password-file = mkOption {
        type = types.path;
        default = "/run/standard-disk/luks-password";
        description = ''
          The path to a file containing the passphrase to encrypt the LUKS partition with.
          Use a root-only file without a trailing newline. The deployer creates
          it on the live installer, not the installed filesystem.
        '';
      };

      persistent-swap-size = mkOption {
        default = null;
        example = "16G";
        type = types.nullOr types.str;
        description = ''
          If this option is set, a persistant subvolume will be created and
          mounted to `/swap` and this value is set to `swap.swapfile.size`.
          Being persistent, it is suitable for hibernation. For an ephemeral
          swap, you can simply create a swapfile in `/` or `/var/`.
        '';
      };

      impermanence = {
        enable = mkEnableOption "Impermanence (ephemeral root)";

        old-roots-retention-days = mkOption {
          type = types.nullOr types.ints.positive;
          default = 30;
          description = ''
            Minimum days of recovery after the first time-synchronized sweep.
            The two newest roots are always retained; there is no count cap.
            With `null`, newly retired roots are marked for deletion on the
            next post-boot sweep without a grace period. Older retained roots
            are left alone until retention is re-enabled.
          '';
        };

        persist-mountpoint = mkOption {
          type = types.str;
          default = "/persist";
          description = "Where the persistent btrfs subvolume is mounted.";
        };

        nix-mountpoint = mkOption {
          type = types.str;
          default = "/nix";
          description = "Where the nix store btrfs subvolume is mounted.";
        };

        persist = {
          directories = mkOption {
            type = types.listOf types.str;
            default = [ "/var/lib/nixos" ];
            description = ''
              System directories to persist. `/var/lib/nixos` is persisted by default
              so dynamically allocated user and group IDs remain stable across boots.
            '';
          };
          files = mkOption {
            type = types.listOf types.str;
            default = [ "/etc/machine-id" ] ++ filter
              (path: !hasPrefix "${imp.persist-mountpoint}/" path)
              (map (k: k.path) config.services.openssh.hostKeys);
            defaultText = "Machine ID and SSH host keys not already on the persist mount.";
            description = "System files to persist.";
          };
          users = mkOption {
            type = types.attrsOf (types.submodule ({ name, ... }: {
              options = {
                directories = mkOption {
                  type = types.listOf types.str;
                  default = [];
                  description = "Directories under this user's home to persist.";
                };
                files = mkOption {
                  type = types.listOf types.str;
                  default = [];
                  description = "Files under this user's home to persist.";
                };
              };
            }));
            default = {};
            description = "Per-user persistence.";
          };
        };
      };

    };

    imports = [
      inputs.disko.nixosModules.disko
      inputs.impermanence.nixosModules.impermanence
    ];

    config = {
      disko.devices.disk.main = {
        type = "disk";
        device = cfg.device;
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              size = cfg.esp-size;
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "fmask=0077" "dmask=0077" ];
              };
            };
            luks = {
              size = "100%";
              content = {
                type = "luks";
                name = cfg.luks-name;
                passwordFile = cfg.luks-setup-password-file;
                settings.allowDiscards = true;
                content = {
                  type = "btrfs";
                  extraArgs = [ "-f" ];
                  subvolumes = let mountOptions = [ "compress=zstd" "noatime" ]; in {
                    "/root"    = { inherit mountOptions; mountpoint = "/"; };
                    "/nix"     = { inherit mountOptions; mountpoint = cfg.impermanence.nix-mountpoint; };
                  } // (optionalAttrs (cfg.impermanence.enable) {
                    "/persist" = { inherit mountOptions; mountpoint = cfg.impermanence.persist-mountpoint; };
                  }) // (optionalAttrs (cfg.persistent-swap-size != null) {
                    "/swap"    = { mountpoint = "/swap"; swap.swapfile.size = cfg.persistent-swap-size; };
                  });
                };
              };
            };
          };
        };
      };

      # Reset the root subvolume after LUKS is unlocked but before systemd mounts it
      # as /sysroot. This must be an initrd unit rather than a legacy stage-1 hook.
      boot.initrd.systemd.services.reset-root = mkIf imp.enable {
        description = "Reset the ephemeral Btrfs root subvolume";
        requiredBy = [ "sysroot.mount" ];
        before = [ "sysroot.mount" ];
        requires = [ "cryptsetup.target" ];
        after = [ "cryptsetup.target" ];
        unitConfig.DefaultDependencies = false;
        path = rootTools;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = roots "rotate";
      };

      systemd.timers.prune-roots = mkIf imp.enable {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitActiveSec = "1h";
        };
      };

      systemd.services.prune-roots = mkIf imp.enable {
        description = "Expire retired Btrfs roots";
        after = [ "multi-user.target" ];
        path = rootTools ++ [ pkgs.systemd ];
        serviceConfig = {
          Type = "oneshot";
          PrivateMounts = true;
        };
        script = optionalString (retention != null) ''
          if [[ $(timedatectl show -p NTPSynchronized --value) != yes ]]; then
            echo "Deferring archive maintenance until the clock is synchronized"
            exit 0
          fi
        '' + roots "prune";
      };

      # Disko owns the device, filesystem type and subvolume options.
      fileSystems = mkIf imp.enable {
        "${imp.persist-mountpoint}".neededForBoot = true;
      };

      # Impermanence: declare what to persist.
      environment.persistence."${cfg.impermanence.persist-mountpoint}" = mkIf cfg.impermanence.enable {
        hideMounts = true;
        directories = cfg.impermanence.persist.directories;
        files = cfg.impermanence.persist.files;
        users = cfg.impermanence.persist.users;
      };
    };
  };
}
