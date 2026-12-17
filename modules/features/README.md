## airgap

Disables every network-facing service and driver class this repository
knows how to name, for a host that must never come up on a network.

This is best-effort, not a hard isolation guarantee: the
`blacklistedKernelModules` list names specific drivers (`iwlwifi`, an Intel
Wi-Fi chipset; `igc`, an Intel 2.5G Ethernet chipset; several Bluetooth
drivers), not device classes, so it is only as complete as this list is for
whatever hardware the host actually has. The `networking.*` overrides
(`interfaces = mkForce {}`, no DHCP client, no NetworkManager, no
networkd) are the real, hardware-independent guarantee — they mean an
unlisted interface comes up without an address rather than not at all.
Currently imported by exactly one host, `cryptid`
(`hosts/cryptid/scripts.nix`), whose ISO must handle arbitrary hardware; if
this module gains a second consumer with different hardware, audit the
blacklist against that hardware before trusting it.

## auto-login

Auto-logs a user into the display manager and, optionally, getty.

## hifi-audio

Enables the standard PipeWire audio stack with ALSA, 32-bit ALSA, PulseAudio
compatibility, and realtime scheduling support.

## inference

Reusable local LLM inference host feature backed by InfereNix.

Declares the `inferenix` flake input beside its sole consumer, configures
`services.inferenix.qwen38` and/or `services.inferenix.qwen4` systemd units
with TOML configs and optional Qwen-Image-2.1-Turbo
image generation (`sd-cli`), optionally opens their ports on a
single firewall interface (such as `tailscale0`), enforces mutual exclusion
when multiple models are configured, grants the service user passwordless
polkit control over enabled units, and installs the `inference` management
helper (`start`, `stop`, `restart`, `status`, `logs`, `prepare`, `config`,
`list`).

## isolive-minimal

Creates a minimal NixOS installer ISO file no grub countdown, optimized for image size. Builds on `isolive`, trimming further: no firmware blobs, wireless, documentation, fonts, speech synthesis, graphics acceleration, or sound/input services.

## isolive

Creates a minimal NixOS installer ISO file no grub countdown or `wpa_supplicant`.

Use `networking.wireless.enable = lib.mkForce true;` if you want to re-enable `wpa_supplicant`

## local-cache

# local-cache

Exports enabled-on-import NixOS and Nix-on-Droid modules for a trusted HTTP
binary cache. Defaults target APC's tailnet cache and first signing-key
rotation. If the public key has not been committed yet, the module warns and
leaves Nix's substituters unchanged.

## memory-manager

# memory-manager

Compressed swap plus userspace early-OOM killer.

The kernel's own OOM killer only acts once reclaim has already failed, by
which point the machine has usually spent minutes thrashing and is
unresponsive. `earlyoom` watches free memory from userspace and kills the
biggest consumer while the system is still interactive. Disables systemd.oom
by default to avoid unpredictable races.

zram gives that killer somewhere to fall back to: compressed swap in RAM
absorbs an allocation spike (a large `nix eval`, say) instead of turning it
straight into a kill. Both halves are independently switchable, because a
guest that wants swap headroom does not necessarily want desktop
notifications, and vice versa.

## nas

Provides optional NFS mounts for the Cauldron, Vault, Pocket, and Services
NAS shares. Each share can be enabled independently and mounted read-only.
`nas.mountpoints` exposes the enabled paths for consumers such as host
filesystem access policies.

Enabled shares are optional to boot. Services that read or write one are
expected to declare `RequiresMountsFor` against their data root so only the
consumer fails when a share is absent, and order themselves after
`nas-detach.service` so they stop before shutdown detaches the shares.

With scripted networking, enabled shares also order network.target after
interface address configuration, keeping addresses until NFS has stopped.

## nix-store-signing

# nix-store-signing

Exports the disabled-by-default NixOS `nix-store-signing` feature and the
`provision-nix-store-signing-key` repository app.

The provisioning app generates a caller-named Nix binary-cache key, encrypts
its secret half to every administrative Age recipient plus any recipients
supplied by the caller, and writes only `<name>.nsk.age` and `<name>.nsk.pub`
in the current directory.

The NixOS feature deploys a configured encrypted signing key through Agenix
and installs `sign-nix-store`, which recursively signs the supplied
installables. Importing the module does not enable deployment.

## pgp

Wires a primary OpenPGP fingerprint into GPG and Git commit signing.

## printer-brother-hl-l2320d

Enables CUPS, a PDF printer, and the configured Brother HL-L2320D printer.

## server-hardening

Baseline kernel and service hardening for network-facing server hosts.

Routing and address-family policy belong to the host. Services with tested
AppArmor profiles enable the mechanism themselves; the baseline does not.
See docs/security-hardening.md for the policy and validation requirements.

## ssh-client

Exports `flake.modules.nixos.ssh-client`, the dormant Home Manager option
interface `ssh-known-hosts`, and `flake.modules.homeManager.ssh-client`.
The NixOS feature deploys the
host-named client identity through Agenix when its ciphertext exists and
otherwise warns without blocking bootstrap. The Home Manager feature enables
the opinionated SSH program module and selects
`~/.ssh/id_ed25519_<lowercase-hostname>` for registered host user
environments. Consumers may prepend higher-priority identities through
`ssh-client.identityFiles`; an empty list disables identity selection.
`ssh-client.knownHosts` declares SSH host keys grouped by DNS domain, and
accepts additive entries from compositions such as `tailnet-client`.
Repository-managed common, tailnet, and fleet-wide host keys are enabled
independently through `knowCommonHosts`, `knowTailnetHosts`, and
`knowFleetHosts`.

Design tradeoff: `~/.ssh/known_hosts` is rendered as a read-only Nix
store symlink from `ssh-client.knownHosts`, so `ssh` cannot append a TOFU
entry for any host not declared in the repository — connecting to an
undeclared host is a hard failure until the flake is edited (or you use
`sshu`, a shell app from `standard-terminal`'s script catalog, which
disables host-key checking entirely rather than recording a key). This is
deliberate: it keeps known-hosts state reproducible and
auditable instead of accreting client-local TOFU state. See
`docs/secrets.md` for the escape hatches.

## ssh-host

# ssh-host

Exports `flake.modules.nixos.ssh-host` and
`flake.modules.nixOnDroid.ssh-host`. Both module classes expose the common
`ssh-host` interface; only NixOS additionally exposes `ssh-host.initrd`.

Importing either module enables an SSH server. `allowUsers` selects the
accounts to which login keys are attached. `allow-administrative-access`
authorizes the complete administrative primary/recovery key set and defaults
to true. `authorizedKeys` is an empty-by-default, additive list for any other
login identities. Host public keys are never login identities and must not be
added to either set.

Each platform generates or consumes one persistent Ed25519 host key at
`hostKeyPath`. The default filename is `ssh_host_ed25519_key_<hostname>`,
where the hostname is normalized to lowercase. NixOS owns service and
firewall lifecycle. Nix-on-droid instead installs explicit start/stop
commands because Android provides no compatible service manager.

When NixOS initrd SSH is enabled, its root login receives the same additive
administrative and explicit authorization set. Its host key is always
distinct from the system host key.

Automates some opinionated configuration for providing remote ssh access. If more granular control is desired, you should avoid using this.

When configuring hosts for pre-boot ssh (`initrd.enable`):
- an ED25519 ssh key must be present at `initrd.hostKeyPath` to be passed along by `initrd.secrets`. Don't use your system host key (`hostKeyPath`).
- the system will probably need to configure `systemd.network`
- may need to set `boot.initrd.availableKernelModules` for network hardware availability (use `lspci -v | grep -iA8 'network\|ethernet'` for that).

> [!CAUTION]
> The initrd copy of this SSH host key is stored unencrypted in bootloader-accessible material. If an attacker gains physical access to it, they could impersonate the server and intercept your LUKS passphrase.

Configures an opinionated OpenSSH host for nix-on-droid using the same
`ssh-host` options as NixOS. It installs `ssh-host-start` and
`ssh-host-stop`; Android does not provide systemd or another reliable
nix-on-droid service lifecycle.

## standard-disk

A disko configuration set up with interactive LUKS and BTRFS for easy reuse.
Persistent swap optional and preconfigured with `/root` `/nix` and `/persist`
subvolumes for compatibility with impermanence et al.

## Semi-Impermanence

When `impermanence.enable = true;` and with `old-roots-retention-days`, old root
subvolumes are moved to `/old_roots/<timestamp>/` on each boot and pruned after
the retention period. These are accessible by mounting the BTRFS device.

### Accessing old roots

```bash
sudo mkdir -p /mnt/btrfs
sudo mount /dev/mapper/<luks-name> /mnt/btrfs
ls /mnt/btrfs/old_roots/
sudo umount /mnt/btrfs
```

### Restore files from an old root

Mount the top-level Btrfs filesystem as above and copy the required files from
`/mnt/btrfs/old_roots/<timestamp>/`.

### Manually delete old roots

```bash
sudo mkdir -p /mnt/btrfs
sudo mount /dev/mapper/<luks-name> /mnt/btrfs
sudo btrfs subvolume delete --recursive /mnt/btrfs/old_roots/<timestamp>
sudo umount /mnt/btrfs
```

### Booting old roots (nope)

Replacing the `root` subvolume itself is not a temporary rollback: with
impermanence enabled, it will be archived and replaced again during the
next boot. To boot a restored root, first deploy a configuration with
`impermanence.enable = false`, then replace `root` while booted from
external media.

**Retained roots should be viewed as **recovery archives**, not bootable rollbacks.**

### Future Improvements

These operations, and more, may be made into interactive quality-of-life
applications in the future.

## standard-terminal

Implements the interactive terminal feature and packages every direct
`data/features/standard-terminal/scripts/*.nix` declaration. Each script
file must return a script declaration whose name and package name match its
filename. Declarations can disable themselves from their supplied context.

`flake.modules.homeManager.standard-terminal-tailnet` is the dormant option
interface declaring `standard-terminal.tailscale.domain`; the Tailscale
feature imports it to supply the suffix. The Nix-on-Droid adapter shares the
terminal programs and Nushell configuration, but omits Ghostty.
Bash and Nushell functions adapt the external ncd helper so it can change
the current shell's directory to the cached local flake root.
`nwhere` prints that cached flake reference without fetching or changing it.
`hbuild` uses the same cached target and --flake override as `hswitch`.
`nup` updates the cached flake, automatically repairing and verifying the
Caddy plugin source hash for local checkouts containing its source manifest.
`nup-refresh-caddy` performs only that repair from the current flake root.
`pw` generates Diceware passphrases in any shell, defaulting to 4 to 7 words
joined by underscores and a random number of fully uppercased words.
--words, --caps, and --sep override those defaults. Random choices use the
operating system's random source, including word positions to uppercase.
`lsblkrm` lists removable block devices as a table, or preserves lsblk's
JSON structure with --json for structured consumers. A thin Nushell adapter
returns device records so its existing pipelines and table display work.
`ngc` previews profile pruning and requires confirmation before store GC.
It retains generations newer than `--older-than 14d`, the newest
`--keep-last 5` per profile, and the selected generation. NixOS runs it
through sudo; Droid runs it without elevation. It inspects standard system,
per-user, and XDG profile directories, including the caller's XDG_STATE_HOME.
`--clean-roots` also unregisters aged build-result and direnv roots, leaving
project symlinks and manual roots alone. Store GC itself is not age-limited.
`ts-sock` toggles durable OpenSSH ControlMaster sockets at
`~/.ssh/<hostname>_<username>.sock` for tailnet hosts, lists active sockets
with `--list`, and durably closes or cleans all managed sockets with `--exit`.

## steam-gaming

Steam gaming capability for NixOS hosts.

The feature keeps Steam activation, optional Remote Play ingress, and
optional crash-report suppression behind one typed, disabled-by-default
interface. Hosts retain ownership of unrelated GPU, kernel, and hardware
policy.

## tailscale

Reusable Tailscale client feature with neutral connection defaults.

Automatic enrollment still requires services.tailscale.authKeyFile; without
one, use `tailscale up --login-server <URL>` to authenticate interactively.

Attached user environments receive `standard-terminal.tailscale.domain`
through the dormant `standard-terminal-tailnet` option interface.

## telemetry-server

Central telemetry storage, authenticated Grafana, and inbox-only alerts.

Extends telemetry so the collector also ships its own journal. Loki and
Prometheus remain on loopback; a push-only HTTP gateway and Grafana are
exposed through interface-bound sockets, without public domain routes.
Local state is disposable observability data, not a backup of source hosts.
See docs/telemetry.md before changing retention, auth, or notification policy.

## telemetry

Journal collection and host metrics, with interface-bound tailnet ingress.

Fleet defaults select the collector without evaluating another host. Importing
this feature does nothing until telemetry.enable is set. The server uses the
same client and contributes private listeners; extraConfig extends Alloy.
See docs/telemetry.md for the trust boundary and operational limits.

## yubikey

Installs YubiKey tooling, smartcard support, and device rules. Deploys
administrative age, SSH, and OpenPGP stubs for the host's primary user
by default; disable yubikey.administrativeStubs.enable for tooling alone.
