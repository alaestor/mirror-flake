# Secrets and cryptographic identities

This repository keeps public identity metadata, encrypted payloads, and runtime
plaintext in separate layers. The design aims to make recovery possible without
allowing Nix evaluation to observe secret contents.

The fundamental boundary is:

```text
public metadata  ->  self.data     -> may be evaluated
encrypted files  ->  self.secrets  -> may enter the Nix store
plaintext        ->  runtime only  -> must never enter the flake source or store
```

Age encryption protects the payload even if the encrypted repository is copied.
Repository access control is useful defense in depth, but it does not replace
encryption.

## Identity roles

Keys are separated by operational role. Similar filenames or algorithms do not
make roles interchangeable.

| Role | Purpose | Private-material expectation |
|---|---|---|
| Administrative | Human recovery and administration through a hardware token or offline break-glass identity | Primary stubs may be deployable; exportable recovery keys remain offline. |
| SSH client | Authenticate a user or process originating from one device | An encrypted backup exists only when exact identity recovery is required. |
| System SSH host | Identify an installed host and decrypt that host's Agenix secrets | Stable machine state that must survive reinstall or be deliberately rotated. |
| Initrd SSH host | Identify pre-boot SSH used for remote unlock | Stable bootstrap state, always distinct from the system host key. |
| Deployment SSH | Authorize one installation session | Ephemeral; never a secret recipient or persistent identity. |
| Nix store signing | Authorize store paths produced by a trusted builder | Host-bound signing authority, encrypted for runtime deployment and administrative recovery. |
| Agent VM host | Identify an agent microVM guest's sshd to the host that runs it | Not a backup: the guest holds no identity of its own and never decrypts its own key. Encrypted for unattended runtime deployment to its expected host(s), like Nix store signing, never admin-only like a system SSH host key. |

SSH host public keys are not login keys. They must never be added to
administrative or client `authorized_keys` sets.

Administrative authorization is consumed as a set. Routine consumers should use
the normalized administrative Age or SSH collections, rather than selecting one
primary identity, so the recovery path remains present. Selecting one identity
is appropriate only when the operation is inherently role-specific.

## Recipient graph

Ordinary runtime secrets are encrypted to:

1. every host that consumes the secret; and
2. the complete administrative Age recipient set.

```mermaid
flowchart LR
    S[Encrypted runtime secret]
    S --> A[Administrative recovery recipients]
    S --> H1[Consuming host identity]
    S --> H2[Other consuming host identities]
```

Administrative recipients provide recovery; host recipients provide unattended
runtime decryption. A secret must not be encrypted only to its target host,
because loss of that host identity would also destroy the recovery path.

Private host-key backups are the bootstrap exception. Encrypting a private host
key to its matching public key is circular and useless after loss. Host-key
backups are encrypted to administrative recovery recipients, not to themselves.

Agent VM host keys are not this exception, even though the filename shape
looks the same as a system SSH host key's. A guest is not an Agenix host and
never decrypts anything itself, so there is no self-encryption to avoid;
these follow the ordinary runtime-secret rule instead: administrative
recipients plus every host expected to deploy the key (normally the one host
that runs the guest). Encrypting one to administrators only would make the
guest fail to boot with a working sshd on a host that cannot reach an
administrative identity unattended.

Removing a recipient from newly encrypted files does not revoke access to old
ciphertext already possessed by that recipient. Respond to compromise by
rotating the affected identity and the underlying secrets, then re-encrypting
all affected payloads.

## Public-data boundary

`modules/data.nix` exposes public repository data through `self.data`. Identity
data is normalized by role, including:

- administrative Age recipients;
- administrative SSH login keys;
- per-device SSH client public keys; and
- SSH host public keys.

Consumers should use these named representations instead of reparsing files or
combining roles ad hoc. Public keys and fingerprints may enter the Nix store;
credentials and private material may not.

## Encrypted-data boundary

`modules/secrets.nix` exposes a deliberately narrow `self.secrets` interface. It
owns encrypted paths and public recipient metadata, not decryption:

```nix
self.secrets.path "service/example.age"
self.secrets.sshClient "example"
self.secrets.sshHost "example"
self.secrets.sshHostVm "agentvm"
self.secrets.nixStoreSigning "cache.example.org-1"
self.secrets.administrative.sshPrimary
self.secrets.recipients.administrators
self.secrets.recipients.hosts.example
```

Normalized descriptors expose `subpath`, `file`, and `exists`. SSH descriptors
also expose the normalized host and conventional filename; OpenPGP card-stub
descriptors expose the keygrip required for their runtime destination. Consumers
must use these descriptors rather than repeating paths, case normalization, or
keygrips.

`self.secrets` must not grow `read`, `readJSON`, or similar helpers. Evaluation
has no legitimate reason to inspect secret plaintext. Keeping the interface path
oriented also permits the encrypted tree to move behind another repository or
flake input without changing consumers.

Every `.nix` file under `modules/` is evaluated by `nucleus` as a flake-parts
module. Value-only Agenix rules and recipient tables therefore belong outside
that tree, normally with the encrypted repository policy.

## Naming and storage contract

Public identities live under `data/identities/`; encrypted private material
lives under `secrets/`. SSH names encode both role and normalized host name:

```text
data/identities/ssh-client/id_ed25519_<host>.pub
data/identities/ssh-host/ssh_host_ed25519_key_<host>.pub
data/identities/ssh-host-vm/ssh_host_ed25519_key_<guest>.pub

secrets/ssh-client/id_ed25519_<host>.age
secrets/ssh-host/ssh_host_ed25519_key_<host>.age
secrets/ssh-host-vm/ssh_host_ed25519_key_<guest>.age
data/identities/nix-store-signing/<key-name>.nsk.pub
secrets/nix-store-signing/<key-name>.nsk.age
```

`ssh-host-vm` is deliberately a distinct directory from `ssh-host`, not a
`<guest>` entry inside it, so its different recipient rule (above) cannot be
silently "corrected" back to admin-only by a future edit that assumes every
`ssh_host_ed25519_key_*.age` follows the same convention.

Nix store signing key names follow Nix's binary-cache convention: a DNS-like
authority name and a rotation counter, e.g. `<host>.tailnet.<tailnet-domain>-1`
for a host's private builder authority, or `cache.<domain>-1` for a future
public cache. Do not bake a specific host's current rotation counter into
this doc; check `data/identities/nix-store-signing/` for what is actually
provisioned.

Generate a new pair explicitly from a trusted workstation:

```sh
nix run .#provision-nix-store-signing-key -- \
  --key-name "<host>.tailnet.<tailnet-domain>-<rotation>" \
  --recipient "$(grep -v '^#' "data/identities/ssh-host/ssh_host_ed25519_key_<host>.pub" | head -n1)"
```

The app refuses to overwrite either output and writes only `<key-name>.nsk.pub`
and the Age-encrypted `<key-name>.nsk.age` in the current directory. The `nsk`
suffix is this repository's convention for Nix signing keys; Nix itself does
not prescribe an extension. Administrative Age recipients are included by
default; the explicit recipient above gives APC unattended decryption. Move the
files into the public and encrypted paths above, respectively. Plaintext
signing keys must never enter the repository or Nix store.

`flake.modules.nixos.local-cache` and
`flake.modules.nixOnDroid.local-cache` are enabled on import. They default to
the authority, [port](ports.md), and rotation in `fleet.nixCache`. The serving
host passes the same record to the service. Provision and track both new key
files before advancing the fleet rotation; a signer-only override does not
change client trust.
If that public file is absent, they warn and leave the existing
substituters unchanged. `flake.modules.nixos.serve-nix-cache` is the separate,
disabled-by-default service that exposes a host's store through `nix-serve`.
The daemon binds loopback. A systemd socket bound to the configured private
device forwards requests to it. The serving host chooses the device and
opens the cache port only on that interface; clients keep using the same
endpoint. The cache supplies default authority and rotation values to
`nix-store-signing`. Both key deployment and cache admission use the signer's
effective `keyName`, including any host override. If its encrypted key is
absent from the flake source, neither listener starts.

The public client-key representation and encrypted OpenSSH basename need not be
identical, but consumers must follow the repository's normalized interfaces
rather than deriving paths independently. Initrd host identities add an
`_initrd` suffix and remain distinct from system host identities.

Encrypted files must be tracked before evaluating the Git-backed flake. An
untracked ciphertext file can exist in the working directory while remaining
absent from the flake source seen by Nix.

## Runtime deployment

`self.secrets` describes encrypted material. The NixOS feature that consumes a
secret owns its Agenix declaration, destination, owner, permissions, and service
dependency.

The module-class boundary remains strict:

- NixOS modules decrypt and deploy machine or user files through Agenix.
- Home Manager modules configure consumers and identity ordering, but do not
  assume responsibility for system-level decryption.
- Host-key backups are recovery artifacts, not target-side Agenix secrets.

The shared Agenix host-identity integration defaults to `ssh-host.hostKeyPath`.
Without `ssh-host`, it derives the path under `/etc/ssh` from `hostIdentity`.
A host may deliberately override `age.identityPaths`,
but ordinary runtime secrets should use the stable system SSH host key, never an
initrd, client, or ephemeral deployment key.

Some deployment modules support an incomplete bootstrap repository: if their
optional ciphertext descriptor reports `exists = false`, they warn and omit the
corresponding `age.secrets` entry. Once ciphertext exists, decryption failure is
a hard activation error. It normally indicates an absent host identity, stale
recipient policy, or ciphertext that has not been rekeyed.

Administrative hardware-token stubs are convenience artifacts, not exportable
private-key backups. Deploying a stub still requires the corresponding token to
perform cryptographic operations.

The NixOS `yubikey` feature installs token
tooling and deploys administrative stubs for the host's primary user by default.
Set `yubikey.administrativeStubs.enable = false` for tooling alone. The feature
owns deployment paths and permissions; `self.secrets` supplies the encrypted
material descriptors.

## Stable host identities

System and initrd host identities are long-lived state. Reinstallation must
restore the existing key unless rotation is intentional. A safe provisioning
implementation must:

1. restore the encrypted backup when one exists;
2. refuse to generate a replacement when only the committed public key exists;
3. generate a key only when neither representation exists;
4. verify that restored private material derives the committed public key;
5. encrypt backups to all administrative recovery recipients;
6. stage plaintext with restrictive permissions; and
7. remove temporary plaintext on success and failure.

Rotation is a coordinated change: update the public identity, rekey affected
secrets, update SSH client host-key records, deploy the new private identity, and
verify access before retiring the old one.

Initrd keys require additional care. They are needed before the encrypted root
is unlocked and are ultimately embedded in boot-accessible material. Repository
encryption does not protect against an attacker who can replace an unauthenticated
initrd; authenticated boot is a separate threat-model requirement.

## Verifying SSH host keys

Home Manager renders `~/.ssh/known_hosts` as a read-only store link. This
prevents SSH from saving new keys there, not from connecting. With OpenSSH's
default `StrictHostKeyChecking ask`, accepting an unknown key can allow that
session despite a write warning. Use `ssh -o StrictHostKeyChecking=yes host`
to require a trusted key. Inspect effective settings with `ssh -G host`.

1. Stop on an unexpected change. Check the destination, port and boot stage.
   Compare the offered fingerprint with one obtained independently, for example
   by running `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on the system
   console. A network scan alone cannot authenticate the key.
2. Restore the original identity after an accidental replacement. For an
   intended rotation, follow [Stable host identities](#stable-host-identities).
   Update the verified public key at its source: the registered system host
   key for tailnet DNS, `modules/fleet/known-hosts.nix` for fleet aliases,
   `data/features/ssh-client/known-hosts/<domain>.txt` for common entries,
   or the contributing `ssh-client.knownHosts` definition for local policy.
3. Reactivate the affected Home Manager environment. Check the entry with
   `ssh-keygen -F host` (use `'[host]:port'` for a nonstandard port), then
   reconnect with strict checking. Do not edit or remove the managed link.

For disposable connections only, `sshu` sets `StrictHostKeyChecking=no` and
`UserKnownHostsFile=/dev/null`. It ignores user pins and saves nothing;
system-wide host files still apply. It cannot verify a replacement key and
is unsafe for recovering from a mismatch.

## Editing and reviewing secrets

The encrypted repository's Agenix rule catalogue is the authority for payload
recipients. Run Agenix from the directory against which those relative paths are
defined, for example:

```sh
cd secrets
nix run ..#agenix -- -e path/to/example.age -i /path/to/admin-identity
nix run ..#agenix -- -r -i /path/to/admin-identity
```

Before merging a secret change, verify:

- the consumer is concrete and owns the runtime destination;
- the rule includes every consuming host and every administrative recipient;
- no plaintext, decrypted diff, or private key was added to the source tree;
- public and encrypted names follow the role-specific convention;
- rekeying completed after recipient changes; and
- affected configurations still evaluate without exposing plaintext.

CryptID is the offline administrative and recovery workflow that produces some
of these identities. Its physical-media and lifecycle model is documented in
[`cryptid-protocol.md`](cryptid-protocol.md).

## Stable host keys during `nixos-anywhere` deployment

Run `deploy-<host>` from inside the writable flake checkout. Supply a dedicated
OpenSSH known-hosts file for the **live installer**, not the installed system
or initrd. Verify the key independently at the installer console before use;
see [Verifying SSH host keys](#verifying-ssh-host-keys). For example, after
checking the target disk and backups for a host named `example`:

```sh
nix run .#deploy-example -- root@192.0.2.10 /path/to/installer_known_hosts
```

The pin applies from initial authorization through installation. Prefer
booting directly into trusted installer media. A kexec environment must
preserve the verified identity; never bypass a mismatch. On ephemeral
systems, the installer checks the mapped device and persist subvolume
before extracting the staged keys.

Before connecting or partitioning, the deployer stages the system identity at
`ssh-host.hostKeyPath` and, when enabled, the separate initrd identity at
`ssh-host.initrd.hostKeyPath`.

With [disk-backed ephemeral root](ephemeral-root.md), both paths default to the early
persist mount under `keys/`. Agenix reads the system private key directly
there, before Impermanence binds individual files. OpenSSH generation is
disabled: a missing identity must be restored, not replaced. Before enabling
this on an existing install, provision the persist subvolume and copy both
identities and their public files to their new paths as root. Verify their
fingerprints and rebuild the initrd before rebooting. Changing the persist
mount or disabling impermanence also requires migrating these keys.

For remote unlock, pin the distinct initrd identity and connect with
`ssh -tt -o StrictHostKeyChecking=yes -p <initrd-port> root@<host>`. The
default restricted session disables forwarding and waits for system password
requests, not exclusively LUKS, even if cryptsetup has not started yet.
Expect disconnection when boot leaves the initrd. Review the administrative
and explicit login keys: `ssh-host` also authorizes them for initrd root.
A stolen initrd key can impersonate the unlock prompt despite SSH pinning.

Backups live at `secrets/ssh-host/ssh_host_ed25519_key_<host>.age`; public
identities live at `data/identities/ssh-host/ssh_host_ed25519_key_<host>.pub`.
Initrd filenames add `_initrd`. Existing backups require the administrative
identity at `secrets/age_sk.txt` and a matching public identity. Missing public
files, public-only identities, decryption errors, and mismatched keys stop
deployment rather than silently replacing an identity. Legacy initrd files
under `secrets/hosts/<host>/` must be migrated first.

When neither representation exists, the deployer generates an Ed25519 key,
encrypts its backup to all administrative recipients, publishes both files
without overwriting existing identities, and stages that same key for the
first installation. Review and commit the generated files. Declare system-key
backups in `secrets/secrets.nix` with administrative recipients only; initrd
backups need no Agenix rule. New system identities also require rekeying their
runtime secrets before those secrets can activate successfully. The deployer
does not edit recipient policy automatically.

Private staging directories use a restrictive umask, and staged private keys
have mode `0600`. Cleanup runs on success, failure, and handled termination
signals. Only persistent host keys enter `--extra-files`; the ephemeral SSH
identity and temporary LUKS passphrase stay in a separate directory. Disko
receives the passphrase through `--disk-encryption-keys`, not the installed
root. The default installer path is `/run/standard-disk/luks-password`.
The prompt preserves spaces and rejects empty input and option-like values
that Disko's password reader would turn into an empty key. The initrd host
key still enters unencrypted boot-accessible material as described above.
