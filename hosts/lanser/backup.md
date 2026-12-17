# Lanser disaster recovery

The recurring repository holds selected **local** service state, not a system
image. Media, downloads, static sites, telemetry history and caches are outside
its scope. Rebuild the operating system from the flake and recover the SSH host
key separately from its administrative Age backup.

## First activation

1. Restore Forgejo to local storage before enabling `lanser.backups.enable`.
   Initialize the recurring repository at `/mnt/Services/backups/lanser`
   explicitly, using the decrypted `lanser-restic-password` Agenix file as
   restic's password file. Verify the mount before initializing; never create
   a fallback repository on the root filesystem.
2. Run `systemctl start lanser-backup.service` and check its journal. If an
   existing Forgejo SSH operation prevents quiescence, let it finish and retry.
   The job brings each stopped service back before it uploads.
3. Restore a snapshot into a scratch directory from another machine. Use the
   repository credential in `secrets/lanser-restic-password.age`. Verify a
   Forgejo repository and import `postgres.sql` into an isolated PostgreSQL
   instance. Use a temporary bootstrap superuser name distinct from the
   production roles when testing a full import.

The daily job captures service files into a root-only staging directory and
removes that copy after the run. Weekly maintenance applies
`lanser.backups.retention`; it cannot prune the separate migration repository.
Restic encryption doesn't protect against deletion by a client that can write
to the repository. Keep a NAS-side recovery point beyond Lanser's write access.

## Recovery

Keep services stopped while placing files at their restored paths. Preserve
numeric ownership, ACLs and xattrs, including systemd's backing directories for
dynamic users. Restore PostgreSQL from its logical dump, not a raw cluster.
Recreate the NAS mounts before restarting services that need them. Verify
Forgejo login and clone, Matrix history, Jellyfin accounts, and torrent resume
before declaring recovery complete.
