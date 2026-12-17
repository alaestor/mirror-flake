# Guard accidental whole-filesystem walks, preserving argv for the delegate.
_find_delegate() {
  command find "$@"
}

find() {
  local arg path leading=1 debug_arg=0 paths=()
  for arg in "$@"; do
    if (( debug_arg )); then
      debug_arg=0
      continue
    fi
    if (( leading )); then
      # Global findutils options precede paths, unlike expression
      # predicates. Inspect paths after them without changing argv.
      case "$arg" in
        -H | -L | -P | -O[0-3]) continue ;;
        -D) debug_arg=1; continue ;;
        --) leading=0; continue ;;
      esac
    fi
    leading=0
    case "$arg" in
      -* | '(' | ')' | '!' | ',') break ;;
      *) paths+=("$arg") ;;
    esac
  done
  (( ${#paths[@]} == 0 )) && paths=(.)
  if [[ "${FIND_ALLOW_ROOT:-0}" != 1 ]]; then
    for path in "${paths[@]}"; do
      if [[ "$(readlink -f -- "$path" 2>/dev/null)" == / ]]; then
        echo "find: refusing to search filesystem root ('$path' -> /); set FIND_ALLOW_ROOT=1 to override" >&2
        return 1
      fi
    done
  fi
  _find_delegate "$@"
}
