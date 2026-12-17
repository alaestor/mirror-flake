## bitmagnet

Bitmagnet DHT indexer and torrent search engine confined to a WireGuard VPN
namespace, sharing the namespace with qBittorrent when present. Bitmagnet
crawls the DHT (it does not scrape tracker websites) and serves a web UI and
GraphQL API. Its Postgres index runs on the host and is reached through a
Unix socket using peer authentication.

This is a private host service, not a public domain composition. Ingress
policy (which networks may reach the mapped ports) stays with the namespace
owner or the host.

## caddy

Shared Caddy instance built with the Cerberus challenge plugin.

The filesystem is read-only outside Caddy's state, logs, private runtime
directory, and temporary storage. Hosts own additional storage boundaries.
NixOS reloads use a private administrative Unix socket, not a TCP listener.
HTTPS virtual hosts default to X25519MLKEM768, X25519, and P-384 key
exchange, excluding P-256, with P-384 ACME certificate keys.

## cinny

Cinny web artifact restricted to a configured Matrix homeserver.

## dufs

Authenticated, read-only media downloads with search and folder ZIPs.
A private filesystem root exposes only named shares and the Nix store.
A service-owned AppArmor profile limits reads, executable mappings, and
execution to the daemon and its fixed account-validation dependencies.
Accounts come from a required runtime environment file, normally agenix;
missing, anonymous, plaintext, or writable account rules fail startup.

## filebrowser

Read-only Filebrowser media service without public ingress policy.
Only its database directory and cache are writable; media remains read-only
even when the underlying storage permits writes.

## forgejo

Local Forgejo software-forge configuration.

Forgejo expects to be reached via shared Caddy reverse proxy (`serve.caddy`),
which terminates TLS itself. Git-over-SSH is served through
the host's existing OpenSSH daemon (the upstream module's default).
State defaults to local storage. Hosts own NAS placement, NAS shutdown
ordering, and any storage-specific SSH authorized_keys workaround.

## headscale

Headscale coordination server with the Headplane administrative interface.

The services listen only on loopback by default. Hosts choose whether to
enable the service and publish it through their reverse proxy.
Headplane has its own account and state, with API-backed administration
but no access to Headscale's private state or process-control integration.

## jellyfin

Local Jellyfin media service and alias-library builder without public
ingress policy. Uses a dedicated service account, read-only media, and
writable application directories. Accelerator devices must be declared
explicitly. Hosts own NAS grants and existing-state account migrations.

## llm-gateway

API-keyed OpenAI-compatible inference gateway for private backends.

Listens on loopback by default and aggregates `/v1/models` from configured
private inference backends (for example, tailnet LLM hosts). Requests are
authenticated with constant-time SHA-256 key verification, restricted by
per-key model/backend allowlists, bounded by concurrency and RPM limits, and
streamed upstream with `Authorization` stripped and `Host` rewritten.

API keys live in a required runtime JSON file supplied via systemd
`LoadCredential` (normally agenix). Invalid or empty key files fail startup.
A service-owned AppArmor profile confines the stateless daemon to its binary,
generated config, runtime credential, DNS/TLS files, and network sockets.

## matrix

Local Tuwunel Matrix service without public ingress policy.

## nix-cache

Private HTTP Nix binary cache backed by the host's Nix store via nix-serve-ng.

Exports `flake.modules.nixos.serve-nix-cache`. Importing it has no effect;
`serve.nix-cache.enable` must be set explicitly. A socket bound to the
selected private interface forwards requests to the loopback daemon.
The host owns the interface-scoped firewall rule.

## torrenting

qBittorrent confined to a WireGuard VPN namespace.
Writes are limited to its profile, downloads, any explicitly configured
workspace paths, and private temporary storage.

This is a private host service, not a public domain composition.
