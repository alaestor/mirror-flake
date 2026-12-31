#!/usr/bin/env bash
set -euo pipefail
updater=$1
export TEST_REPO="$TMPDIR/repo"
mkdir -p "$TEST_REPO/modules/packages"
touch "$TEST_REPO/flake.nix" "$TEST_REPO/edits"
cd "$TEST_REPO"
trap 'echo "update-packages test failed at $LINENO" >&2; cat output >&2' ERR

# Stub the packaged executables; unexpected calls (including lock updates) fail.
git() {
  case "$1" in
    rev-parse) echo "$TEST_REPO" ;;
    diff) cat edits ;;
    *) return 99 ;;
  esac
}
nix-update() {
  [[ "$PWD" == "$TEST_REPO" && "$1" == --flake ]] || return 99
  echo "$2" >> updates
  echo "$*" >> flags
  if [[ "$scenario" != unchanged ]]; then echo "$2" >> edits; fi
  if [[ "$scenario" == update && "$2" == jellium-desktop ]]; then
    echo 'simulated update failure' >&2
    return 1
  fi
}
nix() {
  [[ "$#" == 3 && "$1" == build && "$2" == --no-link && "$3" == .#* ]] || return 99
  echo "${3#.\#}" >> builds
  if [[ "$scenario" == build && "$3" == .#jellium-desktop ]]; then
    echo 'simulated SDK mismatch' >&2
    return 1
  fi
}
export -f git nix-update nix
export scenario
for scenario in unchanged updated update build; do
  : > updates
  : > builds
  : > flags
  status=0
  "$updater" >output 2>&1 || status=$?
  grep -Fxq jellium-desktop updates
  grep -Fq -- '--flake jellium-desktop --version=branch --custom-dep cefArchive' flags
  grep -Fq -- '--flake SSimSuperRes --use-update-script' flags
  if grep -Fxq hello-system updates; then exit 1; fi
  total=$(wc -l < updates)
  case "$scenario" in
    unchanged|updated)
      [[ "$status" == 0 ]]
      cmp updates builds
      grep -Fxq "$scenario: $total" output ;;
    update|build)
      [[ "$status" == 1 ]]
      grep -Fxq 'failed: 1' output
      grep -Fq "failed to $scenario jellium-desktop" output
      grep -Fq 'simulated' output
      grep -Fxq jellium-desktop edits
      if [[ "$scenario" == build ]]; then
        cmp updates builds
      else
        grep -Fxv jellium-desktop updates | cmp - builds
      fi ;;
  esac
done

scenario=updated
: > updates
if "$updater" jellium-desktop hello-system >output 2>&1; then exit 1; fi
[[ ! -s updates ]]
"$updater" --verbose jellium-desktop >output
[[ $(cat updates) == jellium-desktop ]]
grep -Fxq 'updated: 1' output
