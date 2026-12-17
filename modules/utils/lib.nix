/**
  # Shared flake library

  Exposes reusable helpers as `flake.lib`. The helpers defined here are typed
  by the `flake.lib` submodule; other modules may still contribute their own
  helpers through its freeform space.
*/
{
  inputs,
  lib,
  self,
  ...
}:
let
  inherit (lib) mkOption types;

  unitTableType = types.attrsOf (types.attrsOf (types.attrsOf types.number));

  libType = types.submodule {
    freeformType = types.attrsOf types.unspecified;

    options = {
      escapeAppArmorPath = mkOption {
        type = types.functionTo types.str;
        description = "Escape a literal path within a double-quoted AppArmor rule.";
      };

      zipLists = mkOption {
        type = types.functionTo (types.functionTo (types.listOf (types.attrsOf types.unspecified)));
        description = "Pairs two equal-length lists into `{ first, second }` records.";
      };

      math = mkOption {
        type = types.submodule {
          options = {
            pow = mkOption {
              type = types.functionTo (types.functionTo types.number);
              description = "Raises a base to a non-negative integer exponent.";
            };
          };
        };
        description = "Arithmetic that the Nix builtins do not provide.";
      };

      unit-systems = mkOption {
        type = unitTableType;
        description = "Multipliers of the SI and IEC units, by system and quantity.";
      };

      units = mkOption {
        type = types.attrsOf (types.attrsOf (types.attrsOf (types.functionTo types.number)));
        description = "Unit constructors derived from `unit-systems`.";
      };

      mkIsoWriter = mkOption {
        type = types.functionTo types.package;
        description = "Builds a script that writes a NixOS ISO to a block device.";
      };

      mkNixosAnywhereDeployer = mkOption {
        type = types.functionTo types.package;
        description = "Builds a nixos-anywhere deployer for a host.";
      };
    };
  };

in
{

  options = {

    flake.lib = mkOption {
      type = libType;
      default = { };
      description = "Reusable helpers shared by the repository's modules.";
    };

  };

  config.flake.lib = rec {

    escapeAppArmorPath = path: lib.escape [ "\\" "\"" "*" "?" "[" "]" "{" "}" ] (toString path);

    zipLists = first: second:
      if builtins.length first != builtins.length second then
        throw "zipLists: lists must have equal lengths"
      else
        lib.imap0
          (index: value: {
            first = value;
            second = builtins.elemAt second index;
          })
          first;

    math = {
      pow = base: exponent:
        if exponent < 0 then
          throw "math.pow: negative exponents are unsupported"
        else
          lib.foldl' (result: _: result * base) 1 (builtins.genList (_: null) exponent);
    };


    /**
      ## `unit-systems` usage:

      ```nix
      size-in-kilobytes = 10 * self.lib.unit-systems.SI.bytes.kB;
      size-in-mebibits  = 10 * self.lib.unit-systems.IEC.bits.Mib;
      size-in-mebibytes = 10 * self.lib.unit-systems.IEC.bytes.MiB;
      ```
    */
    unit-systems =
    let
      table = base: names:
        let
          exponents = lib.range 0 (builtins.length names - 1);
          pairs = zipLists names exponents;
        in
          builtins.listToAttrs (
            map
              (pair: {
                name = pair.first;
                value = math.pow base pair.second;
              })
              pairs
          );
    in {
      SI = {
        bytes = table 1000 [
          "B"
          "kB"
          "MB"
          "GB"
          "TB"
        ];

        bits = table 1000 [
          "b"
          "kb"
          "Mb"
          "Gb"
          "Tb"
        ];
      };

      IEC = {
        bytes = table 1024 [
          "B"
          "KiB"
          "MiB"
          "GiB"
          "TiB"
        ];

        bits = table 1024 [
          "b"
          "Kib"
          "Mib"
          "Gib"
          "Tib"
        ];
      };
    };

    /**
      ## `units` usage:

      ```nix
      size-in-kilobytes = self.lib.units.SI.bytes.kB 10;
      size-in-mebibits  = self.lib.units.IEC.bits.Mib 10;
      size-in-mebibytes = self.lib.units.IEC.bytes.MiB 10;
      ```
    */
    units =
      builtins.mapAttrs
        (_system: categories:
          builtins.mapAttrs
            (_category: factors:
              builtins.mapAttrs
                (_unit: factor: value: value * factor)
                factors)
            categories)
        unit-systems;

    /**
      Creates a script which writes a NixOS ISO to a block device. `postWrite`
      can add host-specific operations after the ISO has been written.
    */
    mkIsoWriter =
      {
        name,
        pkgs,
        iso,
        postWrite ? "",
      }:
      pkgs.writeShellApplication {
        name = "mkbootable-${name}";
        # `sudo` must stay ambient (it re-execs to root); everything else this
        # script calls is pinned here so a destructive, ordered-before-the-ISO
        # sequence (wipefs/sfdisk before dd) never fails on a missing command
        # after it has already started erasing the target device.
        runtimeInputs = with pkgs; [
          util-linux
          gawk
          coreutils
          gnused
          systemd
        ];
        text = ''
        echo "Starting @ $(date +%Y%m%dT%H%M%S)"

        if [ -z "''${1:-}" ]; then
          echo "Usage: nix run .#mkbootable-${name} -- /dev/sdX"
          printf "\nAvailable removable devices:\n"
          lsblk -d -o NAME,SIZE,TRAN,MODEL,RM -l | awk 'NR==1 || $5 == "1" { $5=""; print }' | column -t | sed 's/^/  /'
          printf "\nWARNING: This is a destructive operation."
          exit 1
        fi

        DEV="$1"

        if [ ! -b "$DEV" ]; then
          echo "Error: $DEV is not a block device"
          exit 1
        fi

        echo "WARNING: This will ERASE ALL DATA on $DEV"
        read -r -p "Press Y to continue, any other key to abort: " -n 1 REPLY
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
          echo "Aborted."
          exit 1
        fi

        printf "\nWiping %s ...\n" "$DEV"
        sudo wipefs -a "$DEV"
        echo ",," | sudo sfdisk --quiet "$DEV"
        sleep 1
        udevadm settle
        sleep 2

        printf "\nWriting ISO to %s ...\n" "$DEV"
        cat "${iso}"/iso/*.iso | sudo dd of="$DEV" bs=4M conv=fsync
        sync
        sleep 1
        udevadm settle
        sleep 2

        ${postWrite}

        echo "Done @ $(date +%Y%m%dT%H%M%S)"
        '';
      };

    /**
      Creates a nixos-anywhere deployer for a host using the `ssh-host` and
      `standard-disk` modules. Pass the SSH target followed by an independently
      verified installer known-hosts file. Restores or creates stable system and optional
      initrd host identities, verifying public keys before partitioning.
    */
    mkNixosAnywhereDeployer = {
      name,
      pkgs,
      system-config,
    }: let
      disk = system-config.standard-disk;
      ssh = system-config.ssh-host;
      # Check the exact mount, not the containing filesystem: /mnt is on
      # the same Btrfs device but its /root subvolume won't survive boot.
      verifyPersist = lib.optionalString disk.impermanence.enable (
        "runSshNoTty " + lib.escapeShellArg ''
          test "$(findmnt -rn -t btrfs -o FSROOT \
            -S ${lib.escapeShellArg "/dev/mapper/${disk.luks-name}"} \
            -M ${lib.escapeShellArg "/mnt${disk.impermanence.persist-mountpoint}"})" = /persist || {
            echo "Refusing to install host keys without the persist subvolume" >&2
            exit 1
          }
        ''
      );
      # OpenSSH takes the FIRST value. Remove the upstream bypass before
      # adding our options, including for ssh-copy-id and NIX_SSHOPTS.
      anywhere = pkgs.nixos-anywhere.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          substituteInPlace src/nixos-anywhere.sh \
            --replace-fail '"-o" "UserKnownHostsFile=/dev/null" "-o" "StrictHostKeyChecking=no"' "" \
            --replace-fail 'step Copying extra files' ${lib.escapeShellArg ''
              step Copying extra files
              ${verifyPersist}
            ''}
        '';
      });
    in pkgs.writeShellApplication {
      name = "deploy-${name}";
      runtimeInputs = with pkgs; [ age age-plugin-yubikey coreutils anywhere openssh ];
      text = ''
        if [[ -z ''${1:-} || ! -s ''${2:-} ]]; then
          echo "Usage: nix run .#deploy-${name} -- root@192.168.0.5 <verified-installer-known-hosts> [options]" >&2
          exit 1
        fi
        TARGET=$1
        INSTALLER_PINS=$2
        shift 2

        echo "[$(date +%Y%m%dT%H%M%S)] Starting deploying '${name}' to '$TARGET'"

        umask 077
        STAGING_DIR=""
        DEPLOY_KEY_DIR=""
        BACKUP_TEMP=""
        PUBLIC_TEMP=""
        cleanup() {
          if [ -n "$BACKUP_TEMP" ]; then rm -f -- "$BACKUP_TEMP"; fi
          if [ -n "$PUBLIC_TEMP" ]; then rm -f -- "$PUBLIC_TEMP"; fi
          if [ -n "$STAGING_DIR" ]; then rm -rf -- "$STAGING_DIR"; fi
          if [ -n "$DEPLOY_KEY_DIR" ]; then rm -rf -- "$DEPLOY_KEY_DIR"; fi
        }
        trap cleanup EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap 'exit 129' HUP

        # Only persistent host keys belong in the tree copied to the target.
        STAGING_DIR=$(mktemp -d)
        DEPLOY_KEY_DIR=$(mktemp -d)
        DEPLOY_KEY="$DEPLOY_KEY_DIR/nixos-anywhere"
        KNOWN_HOSTS="$DEPLOY_KEY_DIR/known_hosts"
        cp -- "$INSTALLER_PINS" "$KNOWN_HOSTS"
        pin_options=(
          "UserKnownHostsFile=$KNOWN_HOSTS" GlobalKnownHostsFile=/dev/null
          StrictHostKeyChecking=yes UpdateHostKeys=no VerifyHostKeyDNS=no
          KnownHostsCommand=none ControlPath=none
        )
        ssh_options=()
        anywhere_options=()
        for option in "''${pin_options[@]}"; do
          ssh_options+=(-o "$option")
          anywhere_options+=(--ssh-option "$option")
        done

        FLAKE_ROOT="$PWD"
        while [ "$FLAKE_ROOT" != / ] && [ ! -f "$FLAKE_ROOT/flake.nix" ]; do
          FLAKE_ROOT=$(dirname "$FLAKE_ROOT")
        done
        if [ ! -f "$FLAKE_ROOT/flake.nix" ]; then
          echo "ERROR: flake.nix not found. Run from inside your flake repository." >&2
          exit 1
        fi
        HOST=${lib.escapeShellArg (lib.toLower name)}
        HOSTKEYS_DIR="$FLAKE_ROOT/secrets/ssh-host"
        PUBLIC_KEYS_DIR="$FLAKE_ROOT/data/identities/ssh-host"
        AGE_IDENTITY_FILE="$FLAKE_ROOT/secrets/age_sk.txt"
        ADMINISTRATIVE_RECIPIENTS=(${lib.concatMapStringsSep " " lib.escapeShellArg self.data.vars.administrativeAgeRecipients})

        ${self.data.read "utils/deploy/stage-host-key.sh"}

        SYSTEM_KEY=${lib.escapeShellArg (toString ssh.hostKeyPath)}
        stage_host_key "ssh_host_ed25519_key_$HOST" "$SYSTEM_KEY" "$HOST"

        ${lib.optionalString ssh.initrd.enable ''
          LEGACY_AGE_FILE="$FLAKE_ROOT/secrets/hosts/$HOST/initrd-hostkey.age"
          LEGACY_PUBLIC_KEY_FILE="$FLAKE_ROOT/secrets/hosts/$HOST/initrd-hostkey.pub"
          if [ -e "$LEGACY_AGE_FILE" ] || [ -e "$LEGACY_PUBLIC_KEY_FILE" ]; then
            echo "ERROR: legacy initrd host-key files found in secrets/hosts/$HOST." >&2
            echo "Migrate them to secrets/ssh-host and data/identities/ssh-host before deploying." >&2
            exit 1
          fi
          INITRD_KEY=${lib.escapeShellArg (toString ssh.initrd.hostKeyPath)}
          stage_host_key "ssh_host_ed25519_key_''${HOST}_initrd" "$INITRD_KEY" "''${HOST}_initrd"
          if [[ $(< "$STAGING_DIR$SYSTEM_KEY.pub") == "$(< "$STAGING_DIR$INITRD_KEY.pub")" ]]; then
            echo "ERROR: system and initrd host identities must differ." >&2
            exit 1
          fi
        ''}

        # Generate an ephemeral deployment identity.
        ssh-keygen \
          -q \
          -t ed25519 \
          -N "" \
          -C "nixos-anywhere-${name}" \
          -f "$DEPLOY_KEY"

        echo "Authorizing ephemeral deployment key on $TARGET..."

        # This is the only connection that should require the YubiKey.
        ssh "''${ssh_options[@]}" "$TARGET" '
          umask 077
          mkdir -p ~/.ssh
          touch ~/.ssh/authorized_keys
          cat >> ~/.ssh/authorized_keys
        ' < "$DEPLOY_KEY.pub"

        # Confirm that SSH can authenticate exclusively with the ephemeral key.
        ssh -n \
          -i "$DEPLOY_KEY" \
          -o IdentitiesOnly=yes \
          -o IdentityAgent=none \
          "''${ssh_options[@]}" \
          -o BatchMode=yes \
          "$TARGET" true

        # create the password file for luks setup
        while true; do
          printf 'Enter LUKS passphrase for partitioning: '
          IFS= read -r -s PASSPHRASE
          echo
          # Disko's passwordFile reader still uses Bash echo -n. A value
          # consisting solely of echo flags would become an empty key.
          if [[ -z $PASSPHRASE || $PASSPHRASE =~ ^-[neE]+$ ]]; then
            echo "Empty or unsupported Disko passphrase. Please try again." >&2
            continue
          fi
          printf 'Confirm LUKS passphrase: '
          IFS= read -r -s PASSPHRASE_CONFIRM
          echo
          if [ "''${PASSPHRASE}" = "''${PASSPHRASE_CONFIRM}" ]; then
            break
          else
            echo "Passphrases do not match. Please try again."
          fi
        done
        # --extra-files is copied only to the installed system, after disko has
        # run. Disko needs this file in the live installer instead.
        LUKS_KEY_FILE="$DEPLOY_KEY_DIR/luks-setup-password"
        printf '%s' "$PASSPHRASE" > "$LUKS_KEY_FILE"
        unset PASSPHRASE PASSPHRASE_CONFIRM
        chmod 600 "$LUKS_KEY_FILE"

        # run nixos-anywhere
        nixos-anywhere \
          -i "$DEPLOY_KEY" \
          --ssh-option IdentitiesOnly=yes \
          --ssh-option IdentityAgent=none \
          --ssh-option BatchMode=yes \
          "''${anywhere_options[@]}" \
          --disk-encryption-keys \
            "${system-config.standard-disk.luks-setup-password-file}" \
            "$LUKS_KEY_FILE" \
          --extra-files "$STAGING_DIR" \
          --flake "${inputs.self}#${name}" \
          --target-host "$TARGET" \
          "$@"

        echo "[$(date +%Y%m%dT%H%M%S)] Finished deploying '${name}' to '$TARGET'"
      '';
    };

  };
}
