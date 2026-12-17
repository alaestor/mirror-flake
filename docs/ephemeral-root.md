# Disk-backed ephemeral root

Enable `standard-disk.impermanence.enable` when each boot should start with an
empty root but you want time to recover forgotten files. Btrfs stores the
working root and retired roots on the encrypted disk. Neither a RAM-backed
root nor a full copy at boot is needed.

After LUKS unlock, the initrd prepares an empty subvolume and atomically
exchanges it with the current root. **Mounting the real root requires a
successful reset.** Ordering alone would let a failed reset boot stale state.
An interrupted preparation can reuse an empty slot. An unexpected layout or
nonempty replacement blocks boot; inspect it from rescue media rather than
bypassing the check.

A retired root is the original, writable subvolume, **not a snapshot,
bootable rollback or backup**. Nested subvolumes move with it. Separate
mounts such as `/nix`, `/persist` and network shares do not. Booting an older
NixOS generation does not restore the corresponding filesystem contents.

## Choose what survives

Disko owns the layout. The module marks the persist mount as needed for
boot. Impermanence exposes selected paths from it at their usual locations.
The host owns the selection under `standard-disk.impermanence.persist`:

- Preserve the default machine ID and `/var/lib/nixos` for stable system
  identity and allocated user and group IDs. Ordinary definitions of
  `files` and `directories` replace their defaults. Include required entries
  explicitly or cover them with a parent directory, not overlapping binds.
- Neither all of `/var` nor all of `/home` survives by default. Inventory
  databases, service credentials, dynamic-user backing paths under
  `/var/lib/private`, queues, logs and user files. A server can persist
  `/var/lib` instead of individual service directories if retaining future
  service state is preferable to reviewing every new write path.
- Keep early consumers independent of later file bindings. Follow the
  [host key and installer procedure](secrets.md#stable-host-keys-during-nixos-anywhere-deployment)
  for SSH, initrd rebuilds and Agenix. A password set only in the disposable
  `/etc/shadow` is not a durable recovery credential.

Treat enabling, disabling or relocating persistence as a migration.
Disabling reset also removes the declared persist mount and bindings.
Back up and verify a restore independently. Populate the intended mounted
storage before services initialize empty state. Preserve ownership, ACLs
and extended attributes; use application-aware database restores.

## Retention and space

Look under `old_roots/` on the Btrfs top level. A new archive is
`pending-ID`, where the old subvolume ID distinguishes even same-second
boots. The first post-boot sweep with synchronized time renames it to
`UNIXTIME-ID` and starts the grace period. The root directory's modification
time says nothing about recent writes deeper in the tree. A machine without
clock sync accumulates pending roots.

By default, pruning waits 30 days and protects the two highest archived IDs.
These are not necessarily successful boots. There is no count cap: a boot
loop could otherwise evict useful data. Setting `old-roots-retention-days`
to `null` explicitly gives up recovery for newly retired roots. The timer
deletes `discard-ID` entries in this mode without waiting for clock sync;
previously retained archives remain. Review legacy names manually.

Monitor **both data and metadata** with `sudo btrfs filesystem usage /` and
check `journalctl -u prune-roots.service`. All subvolumes share capacity.
Pruning runs outside the boot path, so it cannot rescue an allocation failure
during reset. Keep rescue media available to unlock the disk, inspect usage
and free space. Treat retired roots as sensitive: deleted credentials may
still be present.

## Recover a file

Stop maintenance before inspecting archives. Use a private mount point and
mount the top level read-only. Substitute the configured LUKS mapping if it
is not `crypted`.

```sh
sudo systemctl stop prune-roots.timer prune-roots.service
sudo install -d -m 0700 /run/recovery
sudo mkdir /run/recovery/top
sudo mount -t btrfs -o ro,subvolid=5 /dev/mapper/crypted /run/recovery/top
sudo ls -l /run/recovery/top/old_roots
```

Copy the wanted files to persistent storage and verify them **before**
restarting maintenance. Copying only to the active root loses them at the
next reset. For recurring state, update the host's persistence policy too.

```sh
sudo umount /run/recovery/top
sudo rmdir /run/recovery/top /run/recovery
sudo systemctl start prune-roots.timer
```

## Validate before repartitioning

Run the focused checks for the rotation logic and installer contract:

```sh
nix build --no-link .#checks.x86_64-linux.standard-disk .#checks.x86_64-linux.nixos-anywhere-deployer
```

These checks do not install and boot a complete target. Rehearse on a
disposable disk before touching production:

1. Verify the disk by stable ID and serial, firmware mode and EFI loader.
   Replace conflicting filesystem, swap and loader declarations. Test
   independent console recovery and a restore from backups.
2. Verify a wrong installer pin stops deployment. Install with the verified
   pin. Check both host fingerprints and private-key permissions on the
   mounted persist subvolume.
3. Cold-boot and unlock. For remote access, verify the initrd NIC driver,
   firmware, address and [port](ports.md) without relying on stage-2 VPN
   services. Check administrative access, secret decryption and service state.
4. Write distinct disposable and persistent markers. Rebuild the bootloader
   and initrd, then cold-boot again. Verify both SSH identities, machine ID,
   application data and ownership. Confirm the disposable marker is absent
   from the new root and recoverable from the archive.
