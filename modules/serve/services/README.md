## bitmagnet

Bitmagnet DHT indexer and torrent search engine confined to a WireGuard VPN
namespace, sharing the namespace with qBittorrent when present. Bitmagnet
crawls the DHT (it does not scrape tracker websites) and serves a web UI and
GraphQL API. Its Postgres index runs on the host and is reached over the
namespace's private veth, exempt from the tunnel kill switch.

This is a private host service, not a public domain composition. Ingress
policy (which networks may reach the mapped ports) stays with the namespace
owner or the host. Bitmagnet opens the PostgreSQL port on its private
host-side bridge for the database connection.

r,
# Qt-free Go binary, but shared libraries must still map executable.
${builtins.storeDir}/*

mr,
${builtins.storeDir}/*

## caddy

Shared Caddy instance built with the Cerberus challenge plugin.

The filesystem is read-only outside Caddy's state, logs, private runtime
directory, and temporary storage. Hosts own additional storage boundaries.
NixOS reloads use a private administrative Unix socket, not a TCP listener.
HTTPS virtual hosts default to X25519MLKEM768, X25519, and P-384 key
exchange, excluding P-256, with P-384 ACME certificate keys.

r,
${builtins.storeDir}/*

mr,
${builtins.storeDir}/*

## cinny

Cinny web artifact restricted to a configured Matrix homeserver.

## dufs

Authenticated, read-only media downloads with search and folder ZIPs.
A private filesystem root exposes only named shares and the Nix store.
A service-owned AppArmor profile limits reads, executable mappings, and
execution to the daemon and its fixed account-validation dependencies.
Accounts come from a required runtime environment file, normally agenix;
missing, anonymous, plaintext, or writable account rules fail startup.

mr" "$path/lib64/** mr" ];
} packages;
in
{
imports = [ self.modules.nixos.service-hardening ];

options.serve.dufs = {
enable = lib.mkEnableOption "authenticated read-only media downloads";
address = lib.mkOption {
type = lib.types.enum [ "127.0.0.1" "::1" ];
default = "127.0.0.1";
description = "Loopback listener behind the public reverse proxy.";
};
port = lib.mkOption {
type = lib.types.ints.between 1024 65535;
default = 8087;
description = "Private HTTP listener port.";
};
shares = lib.mkOption {
type = lib.types.attrsOf absolutePath;
default = { };
example = { Films = "/srv/media/films"; };
description = "Public folder names mapped to read-only host directories. All accounts see the same shares.";
};
authFile = lib.mkOption {
type = lib.types.nullOr absolutePath;
default = null;
description = ''
Required runtime EnvironmentFile defining DUFS_AUTH. Each account
must use a SHA-512 crypt hash and @/:ro; separate accounts with |.
Keep it out of the Nix store, for example through agenix.
'';
};
};

config = lib.mkIf cfg.enable {
serviceHardening.units.dufs = { };

security.apparmor = {
enable = true;
policies.serve-dufs.profile = ''
profile serve-dufs flags=(chroot_relative) {
${lib.getExe config.services.dufs.package} rix,
# The fixed ExecStartPre guard needs Bash. It inherits this same
# policy, including the absence of general write permissions.
${lib.getExe validateAuth} rix,
${lib.getExe pkgs.bash} rix,
${builtins.storeDir}/** r,
include "${libraryRules [ config.services.dufs.package pkgs.bash ]}"
owner /proc/[0-9]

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

r,
${builtins.storeDir}/*

mr,
${builtins.storeDir}/*

mr,
${forgejo.stateDir}/repositories/*

rix,
${forgejo.stateDir}/repositories/** l,
${cfg.dataRoot}/ rw,
${cfg.dataRoot}/** rwk,
owner /run/forgejo/ rw,
owner /run/forgejo/** rwk,
/run/credentials/forgejo.service/** r,
/etc/hosts r,
/etc/resolv.conf r,
/etc/nsswitch.conf r,
/etc/ssl/** r,
/etc/localtime r,
/etc/machine-id r,
/proc/** r,
/sys/** r,
owner /tmp/** rwk,
/dev/null rw,
/dev/tty rw,
/dev/urandom r,
network inet,
network inet6,
network unix,
signal (receive) peer=unconfined,
signal (send, receive) peer=serve-forgejo,
}
'';
policies.serve-forgejo-ssh.profile = ''
profile serve-forgejo-ssh ${lib.getExe forgejo.package} flags=(attach_disconnected) {
${lib.getExe forgejo.package} rix,
${forgejo.package}/bin/.forgejo-wrapped rix,
${lib.getExe pkgs.bash} rix,
${lib.getExe pkgs.bashNonInteractive} rix,
${pkgs.git}/bin/git rix,
${pkgs.git}/libexec/git-core/* rix,
${pkgs.coreutils}/bin/* rix,
${pkgs.coreutils-full}/bin/coreutils rix,
${pkgs.findutils}/bin/* rix,
${pkgs.gnugrep}/bin/* rix,
${pkgs.gnused}/bin/* rix,
${pkgs.gnupg}/bin/* rix,
${builtins.storeDir}/** r,
${builtins.storeDir}/*

mr,
${builtins.storeDir}/*

mr,
${forgejo.stateDir}/repositories/*

## headscale

Headscale coordination server with the Headplane administrative interface.

The services listen only on loopback by default. Hosts choose whether to
enable the service and publish it through their reverse proxy.
Headplane has its own account and state, with API-backed administration
but no access to Headscale's private state or process-control integration.

r,
${builtins.storeDir}/*

mr,
${builtins.storeDir}/*

mr,
owner /var/lib/headscale/ rw,
owner /var/lib/headscale/** rwk,
owner /run/headscale/ rw,
owner /run/headscale/** rwk,
/etc/hosts r,
/etc/resolv.conf r,
/etc/nsswitch.conf r,
/etc/ssl/** r,
/etc/localtime r,
/etc/machine-id r,
/proc/** r,
/sys/** r,
owner /tmp/** rwk,
/dev/null rw,
/dev/urandom r,
network inet,
network inet6,
network unix,
signal (receive) peer=unconfined,
signal (send, receive) peer=serve-headscale,
}
'';
policies.serve-headplane = lib.mkIf headplane.enable {
profile = ''
profile serve-headplane flags=(attach_disconnected) {
${lib.getExe headplane.package} rix,
${lib.getExe pkgs.bashNonInteractive} rix,
${builtins.storeDir}/*-nodejs*-

r,
${builtins.storeDir}/*

mr,
${builtins.storeDir}/*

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

r,
${builtins.storeDir}/*

mr,
${builtins.storeDir}/*

mr,
owner /var/lib/${config.services.matrix-tuwunel.stateDirectory}/** rwk,
owner /var/lib/${config.services.matrix-tuwunel.stateDirectory}/ rw,
owner /var/lib/private/${config.services.matrix-tuwunel.stateDirectory}/** rwk,
owner /var/lib/private/${config.services.matrix-tuwunel.stateDirectory}/ rw,
owner /run/tuwunel/** rwk,
/run/systemd/notify w,
/etc/hosts r,
/etc/resolv.conf r,
/etc/nsswitch.conf r,
/etc/ssl/** r,
/etc/localtime r,
/etc/machine-id r,
/proc/** r,
owner /proc/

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

r,
# Qt plugins and shared libraries must be mapped executable.
${builtins.storeDir}/*

mr,
${builtins.storeDir}/*
