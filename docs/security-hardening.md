# Host hardening

`server-hardening` supplies shared kernel restrictions, a host firewall,
sudo-rs policy. It does not enable unused AppArmor infrastructure or define a host's network
topology or promise that every service is confined.

## Ownership

Registry-managed NixOS hosts default to IPv4-only networking through
`global-config`. With `networking.enableIPv6 = false`, it also adds
`ipv6.disable=1` to the kernel command line. This disables the complete IPv6
stack, including loopback and overlay addresses, rather than relying on
per-interface sysctls that NetworkManager can reverse. Android networking and
guests built outside the host registry do not inherit this policy.

Changing this boot-time policy requires a reboot. A rebuild alone does not
remove an active IPv6 stack. Check `/proc/cmdline`, the IPv6 module's `disable`
parameter, interface addresses, and service health after boot. IPv4-only hosts
must use explicit IPv4 listener addresses where software cannot fall back from
IPv6 sockets. Existing NetworkManager profiles need not be rewritten to enforce
the kernel boundary. The [kernel documentation](https://docs.kernel.org/networking/ipv6.html)
describes the distinction between disabling addresses and disabling all IPv6
operations.

A host can explicitly set `networking.enableIPv6 = true` to opt into dual-stack
networking and omit the disabling boot argument. Review both firewall families,
listeners, DNS, and overlay reachability before doing so. Hosts still own routing
and exceptions to reverse-path validation. Use
`networking.firewall.checkReversePath` for firewall validation;
the kernel's per-interface `rp_filter` is an independent mechanism. Combining
them needs an explicit reason and runtime verification. In particular, a zero
interface value cannot opt out of a global value of one. Network managers can
also change interface values after boot.

Services own their users, filesystem permissions, systemd sandboxes, and any
AppArmor profiles. A service with a tested profile also enables AppArmor, as
Dufs does. Other hosts leave it disabled. Enabling it makes the mechanism available; it does not
load the profiles shipped on its include path or confine unprofiled programs.
Adding a profile requires tests of normal operations and an operation that must
be denied, plus a controlled rollout to already running processes.

CPU-specific mitigations belong with the relevant hardware policy. The generic
baseline retains forced page-table isolation, but does not force Intel KVM
cache-flushing parameters on unrelated processors.

## Service accounts and shared storage

Registry hosts disable crash-dump storage and processing with `Storage=none`
and `ProcessSizeMax=0`, while retaining crash-event logging. This avoids both
persistent dumps and temporary memory images used for backtraces. Existing
dumps are not deleted by this change and remain subject to tmpfiles cleanup.
See [systemd's configuration](https://www.freedesktop.org/software/systemd/man/latest/coredump.conf.html).
Local journal retention consumes `fleet.logging`; see [telemetry](telemetry.md).
Rebuild/reboot scheduling remains an operator procedure rather than an automatic
flake policy. Boot-time changes still require a reboot to take effect.

NAS client mounts use `nosuid,nodev`. They preserve normal writes and execution,
but ignore executable privilege bits/file capabilities and refuse to interpret
device-special files as local devices. Development shares intentionally do not
use `noexec`. These flags do not protect writable data from deletion by its
owner; recovery requires independent snapshots or backups at the storage owner.

An NFSv4.2-only client can leave its local RPC portmapper disabled. NixOS enables
`rpcbind` by default with NFS support, so opting out requires an explicit host
decision. Before doing so, verify cold mounts and remounts. The
`nfs-v4-client` check exercises both with a disposable export. Keep the
portmapper where other RPC consumers require it.

Jellyfin defaults to its dedicated account and hides home directories. Grant
that account read and directory-traversal access to the media it needs at the
storage owner. Do not reuse an administrator's UID or grant broad group access
to make a NAS mount readable. NFS access also depends on server-side identity
mapping and ACLs, so client-side mode bits alone cannot establish access.

Changing an existing service account requires a migration, not just a new unit.
Stop the service and back up its state first. Check the actual state, cache,
configuration, and log paths and their mounts. Transfer only the local service
state to the new account without following media symlinks or traversing NAS
mounts. Upstream Jellyfin tmpfiles rules set ownership on the configured
directories, not all existing contents. Verify media access as the service
account and test playback, scanning, and transcoding before removing a temporary
host-specific account override.

## Service filesystem and device boundaries

### Build-time sandbox checks

Hosted daemon modules enroll their application units in
`serviceHardening.units` when they enable the workload. The checks inspect the
merged NixOS `serviceConfig` and name the unit and unmet settings when a system
build fails. They cover the service account, capability limits, and basic
filesystem, device, kernel, socket-family, and executable-memory controls. The
checker adds no systemd settings; the workload still owns its sandbox.

Enroll a daemon with `serviceHardening.units.example = { };` inside its enable
guard. List required capabilities in `allowedCapabilities`. For a check that
cannot pass, record a reason under `exceptions.<check>` on that unit. For
example, use `exceptions.MemoryDenyWriteExecute` for a workload that needs a
JIT. An explicitly disabled directive is not an exception by itself.

This checks selected NixOS definitions. It does not inventory units shipped in
packages or started at runtime. Supporting units such as privileged network
setup are outside this first pass. Filesystem roots, NAS grants, and mount
ordering still need workload-specific configuration and runtime checks.
Run `nix build .#checks.x86_64-linux.serve-contracts --no-link` to check
enrollment, exceptions, and rejected configurations.

### Desktop input and the private cache

APC's remapper runs as a dedicated unprivileged account. Udev grants only the
selected receiver interface and uinput; it has no general input-group membership.
The device cgroup permits the input major because hotplug changes event minors,
while DAC limits which event nodes it can open. Uinput still allows synthetic
keyboard events. Filesystem, capability, and network restrictions reduce the
remaining authority. `checks.x86_64-linux.remapper` creates synthetic devices and
tests mapping, a missing receiver, denied unrelated input, and changed-minor
unplug/replug using the real host fragment. Real receiver behavior still needs
verification after an approved deployment.

The binary cache keeps its dynamic non-root identity and daemon connection, but
hides home/NAS/media paths, uses private devices and temporary storage, and drops
all capabilities. Tmpfiles creates `/media` if absent so systemd can mask it at
startup, even if nothing is mounted there yet. PID 1 supplies the signing key
as a credential. The cache's store and signing authority are intentional.
`checks.x86_64-linux.nix-cache` tests the production service sandbox and actual
HTTP substitutions with a disposable signing key, including rejection without
trust. It also tests that only the selected interface can reach the proxy
even when the fixture firewall is off, and that the backend is loopback-only.

### Local printing

On a host that prints only over USB or to PDF, restrict the CUPS service to
loopback IP traffic and keep its local Unix socket. The service cannot change
kernel tunables, load modules, or change the host clock or hostname. It still
sees USB devices and can run the PDF backend's setuid wrapper. Do not hide home
directories when PDF output belongs in the submitting user's Downloads folder.
A future network printer needs an explicit destination policy.

The `apc-printing` VM check starts CUPS through its loopback socket, checks the
declared USB queue, and submits a PDF job as a normal user. Test a physical
page after activation; the fixture has no USB printer attached.

### Caddy reverse proxy

Caddy can write only its configured data and log directories, private runtime
directory, and private temporary storage. Its data directory contains certificate
keys, ACME accounts, and saved configuration, so it must remain persistent and
private. Custom data or log directories require host-owned creation and ownership.
Static content needs read access, not a write exception. `/run` is read-only
except `/run/caddy`.

Caddy's AppArmor profile permits reads of its configuration, the store, and
host-declared `serve.caddy.readOnlyRoots`. Hosts must name content roots here as
well as granting them through the systemd mount sandbox. The profile permits
writes only to Caddy's state, logs, runtime socket directory, and temporary
storage. The unit fails startup if AppArmor or its profile is missing. Restart
an already running Caddy after activation and verify its process label, public
routes, certificate renewal, and graceful reload.

The generated Caddyfile exposes the admin API only at `/run/caddy/admin.sock`,
mode `0600`, inside a service-owned runtime directory with mode `0700`.
NixOS uses this API for graceful reloads, even with fully declarative
configuration. Turning it off would require restarts for configuration changes.
Other local service accounts must not be able to reconfigure the public proxy;
loopback TCP does not provide that isolation. The Caddy account and root retain
full API authority. Keep this boundary when supplying a custom Caddy config.

The transition requires a service restart to create the runtime directory.
Subsequent Nix configuration changes use the existing NixOS reload command,
which reads the socket address from the configuration. Use
`sudo systemctl reload caddy` for a manual reload, rather than a request to
`localhost:2019`. The socket is recreated after a restart and is not persistent
application state.

The sandbox retains only `CAP_NET_BIND_SERVICE` for HTTP and HTTPS listeners.
It resets the packaged unit's ambient capabilities before adding that grant,
so `CAP_NET_ADMIN` does not survive through an inherited unit setting. Kernel,
device, namespace, and syscall restrictions also apply to reload commands.
Keep upstream's socket-buffer sysctls rather than granting network administration
to the proxy.

Hosts own content visibility. For optional NAS content, hide the NAS tree
inside Caddy’s namespace with an empty read-only mount. Expose each enabled
site through a separate read-only host bind mount outside that tree. Have the
source mount pull in the binds and tie their lifetime to it with `BindsTo`
and `After`. Keep those dependencies off Caddy so unrelated routes work
without the share. Grant AppArmor access only to the destination roots.
Symlinks into the hidden tree cannot supply extra content.

Changes inside a site directory appear immediately. If the source directory
itself is replaced, restart its bind mount, not Caddy. A stalled hard NFS
mount can still block requests that read that site.

Run `nix build .#checks.x86_64-linux.caddy --no-link` for the isolated VM test.
It uses the real Cerberus-enabled package and a disposable Pebble ACME server
with short-lived certificates. The test covers issuance and automatic renewal,
proxying before and after static mounts appear and disappear, challenge pages,
file logging, route changes on reload, process capabilities, and sandbox denials.
It also checks authorized socket access, denial for another local user, absence
of a TCP admin listener, and socket recreation after restart.
It does not contact a public CA. After an approved production activation, check
each public route, static-content symlinks, service logs, and normal certificate
renewal. A fixture cannot establish that live DNS and router forwarding work.

### Headscale coordination and Headplane administration

Headscale runs under a separate AppArmor profile granting its private state,
runtime directory, configuration, and ordinary network access, but not other
service or NAS state. Its unit fails startup if AppArmor or the profile is
missing. The profile does not replace the existing service account, bind
address, or firewall policy.

Headplane runs as its own `headplane` account, not the coordinator's account.
It administers Headscale through the authenticated HTTP API and reads the
generated configuration, but cannot access the coordinator's private state or
Unix socket. Native process integration is disabled: Nix owns configuration
changes and service reloads, not the web UI. API-key login, user and machine
management, and enrollment through the API remain available. This separation
does not reduce the authority of an administrator's API credential.

The service makes the host filesystem read-only except for its configured data
directory and private temporary storage. It hides home directories and private
coordinator paths, drops capabilities, restricts devices and process visibility,
and retains executable-memory support for Node's JIT. Hosts own additional
confidentiality boundaries, such as hiding their NAS mount tree.
Headplane also runs under a service-owned AppArmor profile. It grants the
Node launcher, configuration, credential copy, and state directory, but not
other NAS paths or Headscale's private state. A missing profile prevents
startup. The profile retains Node's JIT behavior and does not narrow the
administrator's API authority.

The default cookie secret is generated once inside Headplane's private state.
A custom `serve.headscale.cookieSecretFile` is instead a required systemd
credential source. PID 1 reads it, so its source should remain root-owned and
mode `0400`; Headplane receives only a private, read-only credential copy.
A missing managed secret fails startup rather than silently generating a new
cookie secret. Hosts must order the service after secret provisioning and add
the encrypted payload to restart triggers so rotation refreshes that copy.

Before activating this account change on an existing installation, stop
Headplane and back up its complete data directory, including SQLite sidecars.
Inspect its actual paths, ownership, mounts, and symlinks first. Systemd's
`StateDirectory` ownership handling can recursively transfer an existing local
directory to the new account; do not let that traverse unrelated or shared
state. A custom data directory requires explicit creation and ownership policy.
Preserve the cookie secret to avoid unnecessarily invalidating sessions, and
keep rollback ownership details. Do not change Headscale's state ownership.

Run `nix build .#checks.x86_64-linux.headplane --no-link` for the isolated VM
test. It exercises API-key login and user administration, default-secret
persistence, required-secret and missing-profile failures for both services,
and allowed and denied sandbox operations. Inspect both running process labels
and AppArmor audit records after activation.
Production rollout still requires approval and a check of existing sessions,
administration, and coordinator health after activation.

### Forgejo daemon

The Forgejo service uses an AppArmor profile for its configured state and LFS
root, runtime files, credentials, Git helpers, and ordinary network access.
The unit fails startup if AppArmor or its profile is unavailable. The profile
uses the configured data root rather than assuming local storage; the host's
NAS mount and shutdown ordering remain separate policy. NAS ownership may be
mapped to a different local user, so the data-root rule is path-limited rather
than AppArmor `owner`-limited. Unix permissions still apply.

Git-over-SSH enters through the host's `sshd`, not `forgejo.service`. A second
profile attaches to the Forgejo executable when `sshd` runs an existing
authorized-key forced command; no key rewrite is needed. The service's explicit
profile still labels its web process. Lanser's root-owned authorized-key helper
only returns keys when the SSH profile is loaded in enforce mode, and sshd does
not fall back to a key file for that account. Missing confinement therefore
rejects Git-over-SSH authentication rather than running it unconfined.

Run `nix build .#checks.x86_64-linux.forgejo-apparmor --no-link` for the
local-state VM fixture. It clones and pushes over HTTP and SSH, checks the SSH
hook's label, generated hooks and an LFS upload/download, and rejects unexpected
AppArmor denials. It also removes the SSH profile to check fail-closed
authentication. The fixture does not reproduce the NAS mount, public proxy, or
production SSH port forwarding. After an approved rollout, repeat the workflows
against a new private repository on the live NAS-backed service and inspect its
audit log before relying on SSH for normal pushes.

### Bitmagnet

Bitmagnet uses the host PostgreSQL socket from inside its VPN namespace.
AppArmor sees the server's socket as a disconnected path across the service
mount namespaces. The profile uses `attach_disconnected` and permits reads
and writes to the exact `/run/postgresql/.s.PGSQL.<port>` path, not the
whole directory. Peer authentication checks the Unix account; no namespace
address receives database trust.

Run `nix build .#checks.x86_64-linux.bitmagnet --no-link` to exercise the
daemon with AppArmor enforcing, PostgreSQL TCP disabled and a nondefault
socket port. The VM checks service health, the live database connection and
rejection of another Unix account. It has no external WireGuard peer.

### Media services

Media services treat their libraries as read-only input. Filebrowser writes its
database and cache; Jellyfin writes its configured data, configuration, cache,
and log directories. qBittorrent writes its profile and download directory.
Their systemd units make the remaining filesystem read-only and provide private
temporary storage. They also explicitly protect `/run`: runtime probes on
systemd 262 found that combining `ProtectControlGroups=yes` with
`ProtectSystem=strict` left that mount writable unless it was named in
`ReadOnlyPaths`. Additional writable paths, such as a custom transcode
directory selected in an application's UI, require an explicit unit refinement.
Keep write exceptions narrow; making a parent writable can expose unrelated
state beneath it.

An application's configured default download directory does not describe every
existing torrent's storage. Before restricting qBittorrent, inspect its saved
per-torrent paths as well as its default and temporary directories. Hosts own
any additional write exceptions, bind mounts, and mount dependencies needed to
preserve those locations. When a whole share is intentionally a torrent
workspace, expose that share rather than enumerating changing inbox directories.

Read-only access is not confidentiality. Hosts with several NAS shares should
also hide unrelated shares from each workload. Jellyfin and qBittorrent can
overlay the mount tree with an empty read-only filesystem and bind back only the
required media subtree or torrent workspace. Bind media at its original absolute path so local
alias symlinks still resolve to their NAS targets. New libraries or symlinks
outside the exposed subtree require an explicit host policy change. These
restrictions apply to service processes, not interactive maintenance commands
such as the alias-library builder.

Dufs uses a private filesystem root instead. Only the selected media shares and
the read-only Nix store are bound into it. It has no writable application state
and cannot reach other host directories through its served tree. Its required
runtime authentication file and startup guard prevent an absent or empty secret
from silently enabling anonymous downloads. Test unauthenticated listings,
search, direct files, and archives as well as authenticated reads.

Jellyfin uses a closed device policy. Declare accelerator access through
`services.jellyfin.hardwareAcceleration` or explicit `DeviceAllow` refinements;
changing only the web UI does not grant device access. Retain executable-memory
support for .NET and test FFmpeg subprocesses rather than applying a generic
native-daemon sandbox unchanged.

Validate sandbox changes with both successful state/cache writes and denied
writes outside those directories. Check reads through real media symlinks,
denied access to hidden shares and devices, and application startup. Playback,
scanning, transcoding, authentication, and VPN-failure behavior still need
workload-specific checks before treating the rollout as complete.

### Dufs AppArmor policy

Enabling `serve-dufs` also enables AppArmor. The kernel must already support
AppArmor at activation time, or a reboot is required before starting Dufs.
The unit asserts that AppArmor is active, requires its policy loader, and uses
`AppArmorProfile=serve-dufs` without ignoring errors. A missing profile must
fail startup, not silently run the daemon unconfined.

The policy uses paths relative to the private root. Named shares are readable
under `/media`, with no media write grants. Store files are readable, but
executable mappings are limited to libraries in the generated package closures.
There is no blanket store execution rule. Only the selected Dufs executable,
the fixed authentication guard, and its Bash interpreter have execution grants.
The guard and daemon inherit the same profile, so this is not a shell-execution
prohibition. A shell still has no additional filesystem or network authority.
Keeping one inherited profile avoids a profile transition that would conflict
with `NoNewPrivileges`. TCP socket grants complement the unit's loopback-only
network restriction; AppArmor does not replace it. The profile grants no general
filesystem writes. Existing systemd mount restrictions remain in place.

Run `nix build .#checks.x86_64-linux.dufs-apparmor --no-link` before rollout.
The VM exercises normal operations in complain mode, rejects unexpected audit
events, then repeats listing, downloads, ranges, search, and folder ZIPs in
enforce mode. It checks the actual daemon's process label, unsafe-authentication
failure, and startup failure with a missing profile. A separate probe enters
the same policy without a systemd mount sandbox and requires AppArmor to deny
DAC-permitted reads, writes, execution of an unrelated store executable, and
executable mappings outside the selected library closures.

For an existing deployment, arrange a controlled restart after loading the
policy, inspect `/proc/<MainPID>/attr/current` for `serve-dufs (enforce)`, and
check authenticated public downloads and the kernel audit log. Loading a profile
alone does not confine an already unconfined process. Do not rely on the global
`killUnconfinedConfinables` setting to perform this rollout.

### qBittorrent AppArmor policy

The torrenting feature enables AppArmor and assigns qBittorrent a profile that
permits writes only beneath its profile, configured download directory,
explicit workspace paths, and temporary storage. Use the same workspace paths
for host namespace bind mounts. On shared storage, these paths allow access
regardless of file ownership as reported to AppArmor; filesystem permissions
still apply. The VPN namespace remains the network boundary; AppArmor
does not replace it. The packaged Python interpreter runs search plugins under
the same AppArmor profile and VPN namespace. Install only trusted plugins:
they are code and can access files and networks available to qBittorrent.
The unit refuses to start without active AppArmor or its loaded profile.
After activation, test a normal download, seeding, plugin search, Web UI access,
and VPN recovery. Check the process label and kernel audit log. Restart an
already running unconfined service to apply the profile.

### Tuwunel AppArmor policy

The Matrix service confines Tuwunel to its state and runtime directories,
temporary storage, system configuration, and the Nix store. It does not grant
access to unrelated service state or NAS shares. Startup requires active
AppArmor and the loaded profile; the unit fails closed if either is absent.
After activation, restart Tuwunel, verify a client endpoint and its process
label, and inspect the audit log for denied normal operations.

### LLM gateway AppArmor policy

`serve-llm-gateway` runs as a dedicated, stateless system account with zero
capabilities, a strict read-only filesystem (`ProtectSystem=strict` and
read-only `/run`), `MemoryDenyWriteExecute=true`, and no persistent writable
directories. Its API keys file is delivered by PID 1 through `LoadCredential`
so the underlying secret remains root-owned (`0400`).

Enabling `serve-llm-gateway` enables AppArmor and attaches the
`serve-llm-gateway` profile with `AssertSecurity=apparmor` so the unit fails
closed if AppArmor or the profile is unavailable. The profile grants read/exec
access to the gateway binary, read access to its generated configuration, its
runtime credential path, system DNS/TLS files, and broad read access to
the Nix store, proc and sys within the unit's mount namespace. IPv4/IPv6
socket rules do not restrict destinations. Hosts must enforce backend
network policy separately. The profile grants no general filesystem writes.
Hosts with NAS mounts should still mask `/mnt` on the unit and attach
`restartTriggers` to the encrypted keys file.

## Desktop applications

Desktop app modules keep the AppArmor policy next to the Home Manager program
configuration. A host selects the app's NixOS companion directly or through an
aspect. The companion registers the policy only if the host already enables
AppArmor. Set `security.apparmor.policies.desktop-<app>.state = "disable"` to
opt an individual app out. Hosts supply extra access, such as media roots and
scratch directories; app modules define the baseline.

Keep personal applications such as Jellium opt-in. Pair the NixOS companion
with the Home Manager program on the intended attachment, not in the shared
workstation modules. Use `self.lib.escapeAppArmorPath` for literal paths inside
quoted rules; each application owns its access grants.

NixOS loads the policy and attaches it to the evaluated Nix-store executable.
This covers ordinary desktop and shell launches without separate entry points.
The profile uses the host's primary user's home directory and applies to every
launch of that executable, so it does not grant access to other users' homes.
Rebuild the system and any standalone Home Manager environment together so
their executable paths match. If Home Manager overrides an app's package,
its profile needs to target the new executable as well.
Restart the apps after migrating from the old `apc-*` profile names.
These profiles cannot take effect on a running kernel without AppArmor; a
kernel that lacks it requires an operator-approved reboot. Do not interpret a
successful evaluation as live confinement.

The mpv profile permits read-only access to local home files and configured
NAS roots. Explicit denials cover common credential stores, but this is not a
complete inventory of sensitive files under the home directory. Persistent
writes are limited to mpv's shader cache and screenshot directory. Its
video-clip script is removed; network playback is unsupported. The VM proves
filesystem confinement and automatic profile attachment, but its AppArmor
kernel did not deny an IPv4 connect despite the profile's network rules. Do
not rely on this profile as a network boundary until separately verified.

LibreWolf's profile grants writes to its browser state and cache, Downloads,
and a host-configured scratch directory, if set. It does not grant general home
or NAS access. The VM verifies automatic attachment, a rendered headless page,
and denial of unrelated home files. That does not exercise Plasma, GPU
acceleration, portals, or native-messaging integrations; check those on the
first operator-approved activation and inspect AppArmor audit denials before
considering the desktop rollout complete.

Jellium's profile grants only its application state and cache under the user's
home directory, plus display, audio, and network access needed for remote
streaming. The VM verifies denied unrelated home access, automatic attachment,
and X11 backend selection under Xvfb. Xvfb supplies no usable GPU adapter
for sustained CEF/MPV playback, even without the profile; playback remains a
required live validation after activation.

## Kernel choices

Keep the kernel's default heap zero-on-allocation. Do not enable page poisoning
as an extra production protection: it takes precedence over automatic heap
initialization rather than supplementing it. Poisoning remains a debugging
choice with different coverage and cost.

Do not use `kernel.ftrace_enabled=0` as a portable tracing restriction. Newer
kernels reject that write, leave tracing enabled, and fail the sysctl service.
An actual tracing prohibition needs a separately tested supported mechanism.

The filesystem/protocol module blacklist suppresses autoload aliases; it is not
a kernel-enforced prohibition on loading those modules. Observation and any
future allowlist must distinguish modules loaded during normal operation from
modules needed for boot, recovery, optional hardware, and exceptional workloads.

## Validation

Run `nix build .#checks.x86_64-linux.server-hardening --no-link` and evaluate the
affected host's toplevel before committing policy changes. Evaluation cannot
prove that a running kernel accepts a sysctl or that a workload can access its
data.

For address-family policy changes, also run:

```sh
nix build .#checks.x86_64-linux.ipv4-only --no-link
nix build .#checks.x86_64-linux.ipv4-only-runtime --no-link
```

The policy check covers NetworkManager and an explicit dual-stack exception.
The runtime test boots the IPv4-only policy with NetworkManager, rpcbind, and
tailscaled, requires IPv6 socket creation to fail, and fetches metrics through
the device-bound proxy from a peer. It does not enroll in a real tailnet or
test production DNS and ACLs. Verify those and application compatibility after
deploying to each host.

After activating through the normal deployment workflow, require a successful
`systemd-sysctl.service` and inspect its journal. Boot-parameter changes need a
reboot. Check the boot log's `mem auto-init` report, not just kernel configuration
flags. Removing a sysctl declaration does not itself guarantee that its old
runtime value has been reset; verify effective values after reboot and after
network managers configure their interfaces.
