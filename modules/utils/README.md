## lib

# Shared flake library

Exposes reusable helpers as `flake.lib`. The helpers defined here are typed
by the `flake.lib` submodule; other modules may still contribute their own
helpers through its freeform space.

## `unit-systems` usage:

```nix
size-in-kilobytes = 10 * self.lib.unit-systems.SI.bytes.kB;
size-in-mebibits  = 10 * self.lib.unit-systems.IEC.bits.Mib;
size-in-mebibytes = 10 * self.lib.unit-systems.IEC.bytes.MiB;
```

## `units` usage:

```nix
size-in-kilobytes = self.lib.units.SI.bytes.kB 10;
size-in-mebibits  = self.lib.units.IEC.bits.Mib 10;
size-in-mebibytes = self.lib.units.IEC.bytes.MiB 10;
```

Creates a script which writes a NixOS ISO to a block device. `postWrite`
can add host-specific operations after the ISO has been written.

Creates a nixos-anywhere deployer for a host using the `ssh-host` and
`standard-disk` modules. Restores or creates stable system and optional
initrd host identities, verifying public keys before partitioning.
