extra=(--quiet)
names=()
for arg; do
  case "$arg" in
    -v|--verbose) extra=() ;;
    -h|--help)
      echo "Usage: update-packages [--verbose] [name ...]"
      echo "Update and build local packages against the current lock. Defaults to all candidates:"
      printf '  %s\n' "${candidates[@]}"
      exit 0 ;;
    *) names+=("$arg") ;;
  esac
done

if (( ! ${#names[@]} )); then
  names=("${candidates[@]}")
fi

# Reject the whole selection before editing the first recipe.
for name in "${names[@]}"; do
  if ! printf '%s\n' "${candidates[@]}" | grep -Fxq -- "$name"; then
    echo "Not an update candidate: $name (see --help)" >&2
    exit 2
  fi
done

cd "$(git rev-parse --show-toplevel)"
if [[ ! -f flake.nix || ! -d modules/packages ]]; then
  echo "Run update-packages in the dotfiles flake checkout." >&2
  exit 1
fi

updated=()
unchanged=()
failed=()
log=$(mktemp)
trap 'rm -f "$log"' EXIT

run() {
  if (( ${#extra[@]} )); then
    "$@" >"$log" 2>&1
  else
    "$@"
  fi
}

for name in "${names[@]}"; do
  echo "==> $name"
  before=$(git diff --no-ext-diff -- modules/packages)
  if ! run update_source "$name"; then
    phase=update
  elif ! run nix build --no-link ".#$name"; then
    phase=build
  else
    after=$(git diff --no-ext-diff -- modules/packages)
    if [[ "$before" == "$after" ]]; then
      unchanged+=("$name")
    else
      updated+=("$name")
    fi
    continue
  fi

  failed+=("$name")
  echo "error: failed to $phase $name; candidate edits retained" >&2
  cat "$log" >&2
done

summary() {
  local label=$1
  shift
  echo "$label: $#"
  if (( ! ${#extra[@]} && $# )); then
    printf '  %s\n' "$@"
  fi
}
summary updated "${updated[@]}"
summary unchanged "${unchanged[@]}"
summary failed "${failed[@]}"
(( ${#failed[@]} == 0 ))
