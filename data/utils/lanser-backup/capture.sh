# Invoked by writeShellApplication. Stage selected files on local storage.
tree=$1
forgejo=$2
active=()

resume() {
  if (( ${#active[@]} )); then
    systemctl start "${active[@]}"
  fi
}

cleanup() {
  local status=$?
  trap - EXIT
  resume || status=1
  exit "$status"
}

trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

copy() {
  # Do not cross nested mounts, follow symlinks, or copy generated caches.
  rsync -aHAXxR --numeric-ids \
    --exclude=/var/lib/jellyfin/log \
    --exclude=/var/lib/jellyfin/data/introskipper \
    --exclude=/var/lib/qBittorrent/qBittorrent/cache \
    --exclude="$forgejo/state/log" \
    --exclude="$forgejo/state/data/tmp" \
    -- "$@" "$tree/"
}

capture() {
  local unit
  local first=$1
  active=()
  while [[ "$1" != -- ]]; do
    unit=$1
    if systemctl is-active --quiet "$unit"; then
      active+=("$unit")
    fi
    shift
  done
  shift
  if (( ${#active[@]} )); then
    systemctl stop "${active[@]}"
  fi
  # sshd starts Forgejo Git processes outside forgejo.service. Stopping the
  # web service prevents fresh internal API authorizations but cannot stop a
  # session that was already authorized. Never copy through an in-flight push.
  if [[ "$first" == forgejo.service ]]; then
    local status=0
    pgrep -u forgejo >/dev/null || status=$?
    if (( status != 1 )); then
      echo "Forgejo SSH processes have not drained, or the process check failed" >&2
      return 1
    fi
  fi
  copy "$@"
  resume
  active=()
}

copy /etc/machine-id /var/lib/nixos /srv/jellymedia
# Avoid disconnecting the host for each backup. Capture its persisted node
# identity; the migration archive contains the whole state directory.
copy /var/lib/tailscale/tailscaled.state
capture forgejo.service -- "$forgejo/state" "$forgejo/lfs"
capture tuwunel.service -- /var/lib/private/tuwunel
capture headplane.service headscale.service -- /var/lib/headplane /var/lib/headscale
capture jellyfin.service -- /var/lib/jellyfin
capture qbittorrent.service -- /var/lib/qBittorrent
capture grafana.service -- /var/lib/grafana
capture caddy.service -- /var/lib/caddy

# Capture roles and a consistent dump of each database without copying the live
# cluster or stopping its clients.
runuser -u postgres -- pg_dumpall > "$tree/postgres.sql"
