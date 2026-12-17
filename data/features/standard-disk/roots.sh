# shellcheck shell=bash
# Invoked by reset-root in stage 1 and prune-roots in stage 2.
set -euo pipefail
action=$1 device=$2 retention=$3

fail() {
  echo "standard-disk: $*" >&2
  exit 1
}

subvolume_id() {
  # rootid alone also succeeds on ordinary directories within a subvolume.
  [[ -d $1 && ! -L $1 && $(stat -c %i "$1") == 256 ]] || fail "expected a subvolume at $1"
  btrfs inspect-internal rootid "$1"
}

rotate() {
  local old fresh slot kind=pending
  old=$(subvolume_id root)
  [[ $retention != null ]] || kind=discard
  slot=old_roots/$kind-$old

  # A power loss before the exchange leaves the empty replacement here.
  # After the exchange root already has a different ID, hence a different slot.
  if [[ ! -e $slot && ! -L $slot ]]; then
    btrfs subvolume create "$slot"
  fi
  fresh=$(subvolume_id "$slot")
  local contents
  contents=$(ls -Ab -- "$slot")
  [[ -z $contents ]] || fail "refusing to exchange a nonempty $slot"

  mv --exchange --no-copy -T root "$slot"
  [[ $(subvolume_id root) == "$fresh" && $(subvolume_id "$slot") == "$old" ]] ||
    fail "could not verify root exchange"
}

prune() {
  local path id stamp now cutoff newest=0 previous=0
  if [[ $retention == null ]]; then
    for path in old_roots/discard-*; do
      [[ $path =~ ^old_roots/discard-([1-9][0-9]*)$ ]] || continue
      id=${BASH_REMATCH[1]}
      [[ $(subvolume_id "$path") == "$id" ]] || fail "unexpected archive at $path"
      btrfs subvolume delete --recursive "$path"
    done
    return
  fi

  now=$(date -u +%s)
  cutoff=$((now - retention * 86400))
  local expired=()
  for path in old_roots/*; do
    # Leave legacy timestamps and unrelated entries for manual review.
    [[ $path =~ ^old_roots/(pending|[1-9][0-9]{9,10})-([1-9][0-9]*)$ ]] || continue
    stamp=${BASH_REMATCH[1]} id=${BASH_REMATCH[2]}
    [[ $(subvolume_id "$path") == "$id" ]] || fail "unexpected archive at $path"
    if (( id > newest )); then
      previous=$newest newest=$id
    elif (( id > previous )); then
      previous=$id
    fi

    # Never charge unsynchronized time (including failed boots) against recovery.
    if [[ $stamp == pending ]]; then
      mv -T --no-copy --update=none-fail "$path" "old_roots/$now-$id"
    elif (( stamp <= cutoff )); then
      expired+=("$path")
    fi
  done

  # Keep a recovery floor by subvolume creation order, independent of wall time.
  for path in "${expired[@]}"; do
    id=${path##*-}
    [[ $id == "$newest" || $id == "$previous" ]] || btrfs subvolume delete --recursive "$path"
  done
}

private=$(mktemp -d /run/standard-disk.XXXXXXXX)
top=$private/top
mkdir "$top"
trap 'rmdir "$top" "$private"' EXIT
mount -t btrfs -o subvolid=5 "$device" "$top"
trap 'cd /; umount "$top" && rmdir "$top" "$private"' EXIT
cd "$top"
[[ $(subvolume_id .) == 5 ]] || fail "not the Btrfs top level"
subvolume_id nix >/dev/null
subvolume_id persist >/dev/null
[[ ! -L old_roots ]] || fail "old_roots is a symlink"
mkdir -p -m700 old_roots

case $action in
  rotate) rotate ;;
  prune) prune ;;
  *) fail "unknown action: $action" ;;
esac
