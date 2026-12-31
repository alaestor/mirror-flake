# Hosted services and public domains

The serving architecture separates a workload from the policy that exposes it
to the public Internet. Service modules configure local daemons or artifacts;
domain modules compose selected services into reverse-proxy routes and ingress
rules. The host chooses which compositions exist and which services are active.

The central safety property is:

> Importing a service or domain module has no runtime or public-network effect
> until the corresponding service is explicitly enabled.

## Layers and ownership

| Layer | Export | Owns |
|---|---|---|
| Service | `flake.modules.nixos.serve-<name>` | One local daemon, artifact, or shared serving component. |
| Domain | `flake.modules.nixos.domain-<name>` | A curated service set, public names, proxy routes, TLS/authentication policy, and conditional public ports. |
| Host | `host.<name>.modules` and refinements | Selection, enablement, concrete addresses, storage, secrets, and machine-specific policy. |

Service modules live under `modules/serve/services/`; domain modules live under
`modules/serve/domains/`. Both are ordinary NixOS modules exported by outer
flake-parts modules.

General machine policy remains under `modules/features/`. A module does not
belong under `serve/` merely because a server consumes it.

## Service-module contract

Every service module defines:

```nix
serve.<name>.enable = lib.mkEnableOption "...";
```

All effects are guarded by `lib.mkIf cfg.enable`. This applies equally to a
daemon, a static artifact, a package helper, and shared infrastructure such as a
reverse proxy.

A service owns its local implementation:

- package and systemd configuration;
- wiring the listener address and the deployment's port into the daemon;
- service user and runtime paths;
- reusable, opinionated defaults; and
- packages or checks tightly coupled to that service.

Services should listen on loopback or another private interface by default and
must not open public firewall ports. Use `lib.mkDefault` for values that the
domain or host is expected to refine.

Set deployed fixed listener ports from the [port plan](ports.md). Use those
same assignments or effective daemon settings for proxy routes and firewall
rules. A port assignment never enables a service or opens a firewall by itself.

Service storage defaults must not depend on which storage modules a host
imports. Services can default to local storage and require mounts for their
configured paths. A host that uses a NAS sets those paths explicitly and owns
NAS shutdown ordering and any storage-specific credentials setup.

A simplified service looks like:

```nix
{
  flake.modules.nixos.serve-example = { config, lib, ... }:
    let cfg = config.serve.example;
    in {
      options.serve.example = {
        enable = lib.mkEnableOption "the example service";
        address = lib.mkOption { default = "127.0.0.1"; };
        port = lib.mkOption { type = lib.types.port; };
      };

      config = lib.mkIf cfg.enable {
        services.example = {
          enable = true;
          inherit (cfg) address port;
          openFirewall = false;
        };
      };
    };
}
```

## Domain-module contract

A domain module imports the service modules that it knows how to publish, but
does not enable them. It owns:

- public hostnames and aliases;
- reverse-proxy and static-file routes;
- TLS, authentication, and protocol-specific ingress policy; and
- public firewall ports required by enabled routes.

Every route, virtual host, and port must be conditional on the corresponding
`serve.<name>.enable` value. Importing a domain with every member disabled must
produce no public listener and no workload.

Domain modules may set values intrinsic to the public composition, such as a
protocol's public server name or advertised URL, guarded by the service's enable
option. Consume shared fleet facts when the same public address is used by
clients. Tailnet DNS policy, concrete storage locations, network topology,
credentials, and one-machine exceptions remain host-owned.

Name a domain module after the site or property it composes, not its TLD.
`domain-0x04`, not `domain-0x04cc`. The TLD already lives in the module's
`domain` value, and a name that bakes it in goes stale the moment a domain
moves TLDs, or never fit in the first place: `domain-remotehost` serves both
`remotehost.cc` and `shota.zip`, so there was never one TLD to encode. A
service module scoped to one domain follows the same rule, e.g.
`serve-static-site-0x04` for the static site under `domain-0x04`, plain
`serve-static-site-<name>` again for any other site added later.

## Shared proxy infrastructure

The reverse proxy is shared infrastructure, not a transitive member of every
domain. A host imports it once, then imports any number of domains:

```nix
{
  host.example.modules = (with inputs.self.modules.nixos; [
    serve-caddy
    domain-example
  ]) ++ [
    {
      serve.caddy.enable = true;
      serve.example.enable = true;
    }
  ];
}
```

This avoids repeatedly importing the same exported module through independent
domain graphs and makes ownership of the public listener explicit.

### Plugin source updates

Caddy's plugin source hash depends on both the pinned Caddy version and the
plugin set. The shell-independent `nup` command updates the cached flake
target's lockfile. For local checkouts containing `data/serve/caddy/source.json`,
it then builds the configured proxy's source bundle. Remote references are
passed to `nix flake update --flake` without a local hash refresh. Seed the
shared target cache with a successful rebuild shortcut using `--flake`;
`nwhere` prints the current reference. If the source derivation reports a hash
mismatch, the helper updates `data/serve/caddy/source.json` and rebuilds the
source to verify it. By default, it does not compile Caddy or rebuild the host.
For a local checkout, [`nup --packages`](modules.md#updating-recipes) updates
and builds opted-in recipes after hash verification. `nup --build` builds the
system and activation outputs only after all requested updates succeed.
Neither flag activates a configuration.

Other failures leave the hash unchanged. A failed verification restores the
previous hash but retains the updated lockfile for diagnosis. Review the hash
change together with `flake.lock`; accepting a reported hash is an explicit
dependency update, not an independent authenticity check. After changing the
plugin list, run `nup-refresh-caddy` from the flake root to refresh its hash
without updating inputs.

## Standalone and private services

A host may import `serve-<name>` directly without a domain. This is appropriate
for LAN-only applications, VPN-confined workloads, or services exposed by some
other mechanism. In that case the host owns client ingress policy: interfaces,
firewall rules, proxying, authentication, and reachability. The service still
owns private connectivity to dependencies it provisions. Prefer a filesystem
socket for a local dependency when possible: it can cross network namespaces
without opening a port or adding a VPN egress exception.

The absence of a domain module does not permit a service module to expose itself
publicly by default.

### Shared VPN namespaces

Enabling either `serve.torrenting` or `serve.bitmagnet` requests its namespace
with `lib.mkDefault true` and contributes its own port mappings and connectivity.
Both default to `wgp2p`. The host supplies the WireGuard file and ingress policy
once per namespace, independent of which service uses it:

```nix
vpnNamespaces.wgp2p = lib.mkIf (config.serve.torrenting.enable || config.serve.bitmagnet.enable) {
  wireguardConfigFile = config.age.secrets.p2p.path;
  allowedIngress = [ "192.0.2.0/24" ];
};
```

This example imports both service modules. Guard the declaration with just
the consumers of that namespace: the pinned VPN-Confinement module creates
units for every declared namespace, even with `enable = false`. An enabled
service rejects an explicitly disabled namespace. To use separate tunnels,
set each service's `namespace` and supply the corresponding host policy.

Keep the guard local rather than maintaining a fork or vendored copy of
the networking module for one condition. Prefer a fixed upstream pin when
available. Before dropping the guard, evaluate all four consumer combinations:
with both off, expect no active namespace or tunnel units. With either or
both on, expect one shared namespace and tunnel, with only the
selected consumer units attached.

Bitmagnet connects to local PostgreSQL through `/run/postgresql` using peer
authentication. Keep its Unix account and database role aligned. The configured
PostgreSQL port selects the socket filename, even when TCP is disabled. The
host retains control of PostgreSQL's listeners.

If initial database creation fails after a glibc upgrade, check
`postgresql-setup.service` for a collation version mismatch in `template1`.
Resolve the affected databases' collation mismatch before retrying setup;
changing VPN or socket permissions cannot fix a failed database creation.

## Data and secrets

Large static files and scripts belong under `data/serve/` and are reached through
`self.data`; they should not be embedded into a module solely to avoid a separate
file. Credentials and secret runtime files do not belong in `data/` or literal
Nix configuration. Their encrypted metadata belongs behind `self.secrets`, and
the consuming host or service owns deployment to a runtime path.

### WebRTC streaming

`serve-stream` owns both the room application and MediaMTX. Route the dedicated
origin's root (`/`) to the application over HTTPS, including WHIP and WHEP
session requests. Overwrite `X-Real-IP` at the proxy for rate limiting. Keep
MediaMTX signaling and control on loopback; only the application knows the
per-start relay credential. Do not expose the relay's built-in player or API.
Use a dedicated HTTPS hostname with no other applications on any port:
cookies are host-only but ports do not isolate them. Keep the old Jellyfin
origin separate; never redirect credentials or invitation fragments.

For the cutover, confirm DNS and Caddy certificate issuance for
`stream.shota.zip`. Distribute fresh links under `https://stream.shota.zip/`,
sign back in and replace both the OBS endpoint (`/whip`) and bearer.
`mediaAddress` binds ICE; `additionalHosts` advertises candidates. Keep the
LAN candidate alongside the public name until actual OBS publication and
LAN/WAN playback have been checked over UDP and TCP.

The only persistent state is a runtime JSON file supplied through
`serve.stream.keysFile` and systemd credentials. Encrypt it with agenix and
restart the unit on ciphertext changes. Give each host a unique nonempty
label and an independent random token of 32–256 printable ASCII characters
without spaces. Give the host the `secret` value and store only the `sha512`
value (128 hex characters). Hash the exact token text, not decoded bytes or
a trailing newline:

```sh
keygen --hex 32 --hash sha512
```

```json
{"keys":{"guest":"<128-character SHA-512 digest>"}}
```

Sign in at `/` with the host token. Login restores the host's in-memory
profile at `/manage` without opening a room or changing a broadcast.
The management cookie is scoped to that path. Each login replaces the
previous session for that host. Signing out or reaching the absolute 24-hour
expiry leaves the broadcast and viewer access intact. Management changes
require the revision from the current profile; refresh after a conflict.
Routine polls carry invitation IDs, not codes, passwords or OBS bearers.
Use Show or Copy on demand. Pending invitations remain revocable in either mode.
Relay authentication and session URL signing use independent per-start keys;
only the gateway receives the signing key.

Use non-sensitive labels. The gateway logs management actions and publisher
transitions with the authenticated host label to the service journal. Failed
logins have no label. Do not forward raw relay output or enable Stream access
logs: candidate addresses and session URLs are private. Check both journal
access and central telemetry readers before granting log access. Fleet
retention applies independently of a room's lifetime; restarting or
rotating a key does not remove historical events. Each profile reserves a random
eight-character viewer slug. While closed, the host can randomize it or choose
3–32 lowercase ASCII letters, digits or hyphens (`manage` and `whip` are
reserved). Changing it releases the previous slug.

Configure OBS with the shared `/whip` endpoint and the profile's
independent bearer token. Neither depends on the viewer slug. Keep both host
and bearer tokens private. **Open room** creates a fresh private relay path
and admits viewers and the publisher. The room waits until OBS connects.
End the room before changing the slug or regenerating the bearer.

Rooms default to invite-only. Prepare a shared password before opening or
create, change or remove one while open (12–256 Unicode code points). Changes
affect future joins only. Only open rooms in Invite Only mode can issue
single-use invitations. Hosts can revoke individual invitations until redemption.
Switching to Shared Password generates a password
without revoking invitations already issued. Switching back removes it.
A link fragment (`#invite=` or `#password=`) pre-fills the join form at
`/{slug}`. Explicit redemption grants a room-scoped viewer cookie
that survives playback reconnects. Each grant permits one playback at a
time; after disconnect, allow up to 20 seconds for reader reconciliation.
The gateway retires grants after two minutes without requests or active
playback. MediaMTX limits each broadcast to 16 readers. Eight SDP offers
can negotiate concurrently across rooms; cleanup does not use these slots. Login and join now have separate fixed one-minute windows of 20
attempts per IPv4 address or IPv6 /64, each tracking at most 10,000 sources.
Only enable `behindCaddy` when trusting the local loopback peer to overwrite
`X-Real-IP`. Standalone and preview instances use the socket peer.
Send one JSON object with only the operation's lowercase field. Passwords
cannot consist entirely of whitespace; an empty string removes one. There is no directory or LAN
exception. Authenticated viewers can inspect telemetry at
`/{slug}/metrics`; hosts use the management panel or
`/manage/metrics`. Neither exposes client IP addresses.

With rooms open the gateway samples the private relay API every two seconds.
A missing or incomplete snapshot preserves the last known state. All metrics
panels share one bounded session sample per interval. Failed telemetry
does not count as a lifecycle failure; samples older than five seconds
are marked stale. Three
consecutive failures or a single failed path deletion stop the gateway and
trigger a unit restart. Path changes serialize with lifecycle snapshots,
but a slow control request does not block unrelated status or admission.
An unacknowledged open requires confirmed deletion or the same restart.
The gateway binds before spawning MediaMTX and reaps it on shutdown,
including in the standalone preview. By default a room expires after ten minutes without
a live publisher, including before the first broadcast. Ending or expiring
a room disconnects participants and clears the password, invitations and
viewer grants. The slug and bearer survive until changed or the service
restarts. Restarting the unit (including key rotation) destroys **all**
profiles and broadcasts: sign in again and update the bearer in OBS.

From the flake root, run `nix run .#stream-preview` and sign in at
`http://localhost:18089/` with the disposable token printed in the
terminal. The gateway and MediaMTX run on loopback. Edit files in
`data/serve/stream/web/` and refresh the browser to see changes without
losing the room. Stop with Ctrl-C and rerun for Go or Nix changes.
`nix build .#stream` builds the gateway with its UI embedded.

Build `stream-runtime` for browser publication, playback and teardown against
the real relay, `stream-vm` for the systemd unit behind Caddy (including child
failure restart, key rotation and cross-origin isolation), and `domain-ingress`
for Caddy routing and header handling.
Forward the configured media port unchanged over UDP and TCP to the media
address. The advertised public hostname must resolve to the router's public
address from the relay. Test playback from outside the LAN: loading the
player verifies HTTPS, not media delivery. Use H.264 without B-frames,
short keyframe intervals and Opus for browser compatibility.

### Read-only downloads

`serve-dufs` exposes named shares inside a private filesystem root. All accounts
see the same shares; host paths outside that root are unavailable to the daemon.
The Nix store is bound read-only for the executable and its dependencies. The
service cannot write to the media, and does not follow symlinks outside its
served root. Adding a library requires an explicit share definition.

Accounts belong in a required runtime environment file, normally an agenix
secret. Define `DUFS_AUTH='reader:HASH@/:ro'`, where `HASH` is the complete
SHA-512 crypt output from `openssl passwd -6`. Separate additional account rules
with `|`. The startup guard rejects missing authentication, plaintext passwords,
anonymous rules, and write permissions. Dufs checks authentication before media
listings, search, downloads, and folder archives. Basic authentication requires
HTTPS at the reverse proxy; the daemon listens only on loopback.

To change an account, edit and encrypt the secret, then rebuild the host. Hosts
must add the encrypted payload's hash to the unit's `restartTriggers`, since an
unchanged runtime secret path alone does not restart a service after rotation.
Never put plaintext account data or hashes directly in Nix configuration.

### API-keyed LLM gateway

`serve-llm-gateway` exposes an OpenAI-compatible HTTP gateway on loopback for
aggregating private inference backends (such as tailnet GPU hosts) behind a
reverse proxy. It serves only `/v1/models`, `/v1/models/{id}`,
`/v1/chat/completions`, `/v1/completions`, `/v1/responses`,
`/v1/images/generations` and `/v1/images/edits`, and a loopback-only
`/healthz` probe. Domain compositions proxy only `/v1/*` and omit browser-only
challenges such as Cerberus so API clients can authenticate directly.

The gateway starts serving while the first `GET /v1/models` poll runs.
`/healthz` reports process liveness, not backend readiness. Concurrent
requests share a refresh; request-triggered refreshes have a two-second
cooldown after completion. Disconnecting stops a caller's wait, not the probes.
Offline backends and invalid catalogs disappear from listings rather than
failing startup. Each backend may advertise 0–32 entries in `data`, counted
before filtering or deduplication. Larger catalogs are rejected in full.
Each backend can declare a `hostHeader` so servers enforcing DNS-rebinding
`Host` checks accept proxied requests, and gateway `Authorization` headers are
stripped before forwarding.

Catalog and model detail return advertised IDs, object type, creation time
(zero if unavailable) and a gateway owner label, not backend-specific metadata.
For inference, literal IDs (including names with slashes) take precedence. Otherwise
`<backend>/<model>` selects a host and the gateway forwards only the model
portion, including in multipart image edits. Avoid backend names that collide
with model namespaces. For replicas, lower `priority` wins, then backend name.
A busy preferred backend returns 429 rather than spilling work to another
host. The RPM window counts routed attempts, including concurrency rejections.

Grant backend access separately from model access. A qualified selector
can match either the full selector or its model portion; the selected
backend must still match the key's backend list. Omission allows all
backends. Use explicit lists for scoped keys. The gateway returns 403 for
requests outside the key's model policy and 404 when no permitted backend
offers a matching model. Model IDs are not an isolation boundary within
an engine. Use only trusted backends and review the features they expose
before granting keys. Keep their listeners on private networks.

Top-level JSON field names must be unique.
Inference requires exactly one lowercase `model` field with a nonempty string
and no surrounding whitespace. Image requests may omit `response_format` or
specify it once, in lowercase, with the exact value `b64_json`. The
gateway explicitly requests that format even when omitted. In multipart edits,
these fields must be plain text, not files or transfer-encoded parts.
Repeated image files and structured chat formats remain supported.

Use uncompressed UTF-8 JSON or multipart edits. Inference does not support
query parameters, protocol upgrades, or arbitrary header forwarding.
Configure final backend URLs without `.` or `..` path segments. Neither
discovery nor inference accepts redirects.
Image backends must return HTTP 200 with a JSON body of at most
32 MiB and nonempty base64 images. The gateway returns only `created`
(when nonzero) and `data[].b64_json`, or a gateway error. This excludes
private file URLs and optional metadata. Text responses, including SSE,
stream without image buffering. `maxResponseBytes` limits non-image responses
to 64 MiB by default. The gateway rejects known excess lengths before
forwarding and interrupts streams that exceed the limit after headers.

`maxRequestBytes` caps the whole buffered body at up to 32 MiB. Limit each
request to 256 top-level JSON fields or multipart parts and each model ID
to 1,024 bytes. Before buffering, the gateway reserves one of four slots
until proxying ends. Each key can hold at most `maxConcurrent + 1` slots,
subject to that global limit. Catalog requests have separate capacity
(eight overall, two per key). Admission returns 429 without queueing or
charging inference RPM. Retry after the indicated delay. Process restarts
reset RPM history. Body limits exclude decoder, rewrite and response memory;
measure representative concurrent traffic before raising service budgets.

`upstreamTimeout` limits both the wait for response headers and each
subsequent backend read. Independently, `maxInferenceDuration` limits the
whole upstream request, including active streams, to one hour by default.
Allow for prefill and image generation when setting both. Socket writes time
out after 30 seconds. Use Caddy's default SSE flushing: a negative flush
interval prevents cancellation when the client disconnects.
The completion log distinguishes the HTTP status from an interrupted transfer.

API keys live in a required runtime JSON file supplied to systemd via
`LoadCredential` (normally a root-owned `0400` agenix secret):

```json
{
  "keys": [
    {
      "name": "example-client",
      "tokenSha256": "<64-hex-sha256-of-bearer-token>",
      "models": ["*"],
      "backends": ["*"],
      "maxConcurrent": 2,
      "rpm": 60
    }
  ]
}
```

Issue a separate randomly generated token per user and prefer storing its
SHA-256 digest. A raw `"token"` (at least 24 printable non-space ASCII
characters) is also accepted and hashed in memory. Length checks cannot
establish entropy. Missing, empty or malformed key files fail startup.
Omit optional fields instead of setting null; repeated fields are invalid.
RPM defaults to 60 per key and must be between 1 and 60,000. Validate the
configuration and keys with `--validate-only` before activation.
Rotate keys by updating the encrypted
secret and triggering a unit restart via `restartTriggers`.

Run the `llm-gateway` check for the compiled CLI and `llm-gateway-runtime`
for the confined service behind the domain's Caddy route with a disposable
CA, key rotation, and mock backend. The `domain-ingress` check also verifies
SSE delivery and disconnect propagation. Before opening ingress, verify
real certificate issuance, private backend reachability, and the intended
catalog with a scoped key. Exercise a representative stream and image
request and confirm resource use on the target host. A healthy loopback
probe alone says nothing about backend readiness.

## Extension checklist

When adding a service:

1. Export it as `flake.modules.nixos.serve-<name>`.
2. Define `serve.<name>.enable` with `lib.mkEnableOption`.
3. Guard every effect with the enable option.
4. Keep listeners private and public firewall rules absent.
5. Expose typed options for values that domains or hosts legitimately refine.
6. Put native-language data and scripts under `data/serve/`.
7. Enroll application units in the [sandbox checks](security-hardening.md#build-time-sandbox-checks)
   in the same enable guard. Artifact-only modules have no unit to enroll.
8. Classify the export exactly once in `tests/serve-contracts.nix`. Daemon
   cases declare activation paths and hardened units; artifact cases verify
   enabled output. Both check disabled defaults and firewall changes.
9. Build focused checks separately for runtime behavior. For example,
   `nix-serve-cli` starts the selected binary against a dummy store;
   `serve-contracts` evaluates policy without starting a listener.

When adding it to a domain:

1. Import the service module without enabling it.
2. Gate each public route and port on that service's enable option.
3. Keep public protocol policy in the domain and machine facts in the host.
4. Verify both disabled behavior and the intended enabled combinations.

Validate at least the affected host evaluation. Where practical, test a minimal
module evaluation with the service disabled and enabled; the disabled case is a
security contract, not merely a convenience.

Subdirectory `README.md` files are generated from Nix docstrings. Update the
module docstring when its local interface changes, and keep durable architecture
guidance in this document.
