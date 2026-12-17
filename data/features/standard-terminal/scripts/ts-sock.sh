# Toggle, list, and clean up durable OpenSSH ControlMaster sockets for tailnet hosts.
sock_dir="$HOME/.ssh"

usage() {
  cat <<'EOF'
Usage:
  ts-sock [user@]<host> [ssh arguments...]   Toggle durable SSH control socket (~/.ssh/<host>_<user>.sock)
  ts-sock --list                              List active tailnet SSH control sockets
  ts-sock --exit                              Close all tailnet SSH control sockets and clean stale files
  ts-sock --vm <target|--list|--exit> [args]  Use separate sockets in the shared agent guest
  ts-sock -h | --help                         Show this help
EOF
}

fail() {
  printf 'ts-sock: %s\n' "$1" >&2
  exit 2
}

validate_host() {
  [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]]
}

validate_user() {
  [[ "$1" =~ ^[A-Za-z0-9._][A-Za-z0-9._-]*$ && "$1" != "." && "$1" != ".." ]]
}

parse_socket_file() {
  local path="$1"
  local base="${path##*/}"
  [[ "$base" == *.sock ]] || return 1
  local stem="${base%.sock}"
  [[ "$stem" == *_* ]] || return 1
  local host="${stem%%_*}"
  local user="${stem#*_}"
  validate_host "$host" || return 1
  validate_user "$user" || return 1
  PARSED_HOST="$host"
  PARSED_USER="$user"
}

format_target() {
  local user="$1"
  local host="$2"
  if [[ -n "${TAILNET_DOMAIN:-}" ]]; then
    printf '%s@%s.%s' "$user" "$host" "$TAILNET_DOMAIN"
  else
    printf '%s@%s' "$user" "$host"
  fi
}

# Inspect an existing control socket. Sets CHECK_RC and CHECK_PID (empty when unknown).
check_socket() {
  local sock="$1"
  local out rc=0
  out="$(timeout 5s ssh -S "$sock" -O check -o ControlMaster=no _ 2>&1)" || rc=$?
  out="${out//$'\r'/}"
  CHECK_RC="$rc"
  CHECK_PID=""
  if [[ "$rc" -eq 0 && "$out" =~ pid=([0-9]+) ]]; then
    CHECK_PID="${BASH_REMATCH[1]}"
  fi
}

# Durably close a single socket, tolerating downed remotes, stale files, and wedged masters.
close_socket() {
  local sock="$1"
  local label="${2:-}"
  local suffix=""
  if [[ -n "$label" ]]; then
    suffix=" ($label)"
  fi

  if [[ ! -S "$sock" ]]; then
    return 0
  fi

  check_socket "$sock"
  if [[ "$CHECK_RC" -eq 0 ]]; then
    local pid="$CHECK_PID"
    timeout 5s ssh -S "$sock" -O exit -o ControlMaster=no _ >/dev/null 2>&1 || true

    local attempt
    for ((attempt = 1; attempt <= 20; attempt++)); do
      if [[ ! -S "$sock" ]] && { [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; }; then
        printf 'Closed socket: %s%s\n' "$sock" "$suffix"
        return 0
      fi
      sleep 0.1
    done

    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      kill -TERM "$pid" 2>/dev/null || true
      for ((attempt = 1; attempt <= 10; attempt++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
      done
      if kill -0 "$pid" 2>/dev/null; then
        kill -KILL "$pid" 2>/dev/null || true
        for ((attempt = 1; attempt <= 5; attempt++)); do
          kill -0 "$pid" 2>/dev/null || break
          sleep 0.1
        done
      fi
    fi

    if [[ -S "$sock" ]]; then
      if ! rm -f -- "$sock"; then
        printf 'ts-sock: failed to remove socket %s\n' "$sock" >&2
        return 1
      fi
    fi

    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      printf 'ts-sock: removed socket %s but master pid %s is still running\n' "$sock" "$pid" >&2
      return 1
    fi

    printf 'Closed socket (forced): %s%s\n' "$sock" "$suffix"
    return 0
  elif [[ "$CHECK_RC" -eq 124 ]]; then
    timeout 3s ssh -S "$sock" -O exit -o ControlMaster=no _ >/dev/null 2>&1 || true
    if [[ -S "$sock" ]]; then
      if ! rm -f -- "$sock"; then
        printf 'ts-sock: failed to remove unresponsive socket %s\n' "$sock" >&2
        return 1
      fi
    fi
    printf 'Removed unresponsive socket: %s%s\n' "$sock" "$suffix"
    return 0
  else
    if ! rm -f -- "$sock"; then
      printf 'ts-sock: failed to remove stale socket %s\n' "$sock" >&2
      return 1
    fi
    printf 'Removed stale socket: %s%s\n' "$sock" "$suffix"
    return 0
  fi
}

list_sockets() {
  if [[ ! -d "$sock_dir" ]]; then
    printf 'No active tailnet SSH sockets.\n' >&2
    return 0
  fi

  shopt -s nullglob
  local entry found=0
  for entry in "$sock_dir"/*_*.sock; do
    [[ -S "$entry" ]] || continue
    parse_socket_file "$entry" || continue
    check_socket "$entry"
    if [[ "$CHECK_RC" -eq 0 ]]; then
      local target
      target="$(format_target "$PARSED_USER" "$PARSED_HOST")"
      printf '%s (%s)\n' "$entry" "$target"
      found=$((found + 1))
    else
      printf "ts-sock: ignoring stale socket %s (run 'ts-sock --exit' to clean up)\n" "$entry" >&2
    fi
  done

  if [[ "$found" -eq 0 ]]; then
    printf 'No active tailnet SSH sockets.\n' >&2
  fi
}

exit_all_sockets() {
  if [[ ! -d "$sock_dir" ]]; then
    printf 'No tailnet SSH sockets found.\n'
    return 0
  fi

  shopt -s nullglob
  local entry found=0 had_error=0
  for entry in "$sock_dir"/*_*.sock; do
    [[ -S "$entry" ]] || continue
    parse_socket_file "$entry" || continue
    found=$((found + 1))
    local target
    target="$(format_target "$PARSED_USER" "$PARSED_HOST")"
    close_socket "$entry" "$target" || had_error=1
  done

  if [[ "$found" -eq 0 ]]; then
    printf 'No tailnet SSH sockets found.\n'
  fi
  return "$had_error"
}

if [[ "$#" -lt 1 ]]; then
  usage >&2
  exit 2
fi

case "$1" in
  --vm)
    shift
    [[ $# -gt 0 && "$1" != --vm ]] || fail "--vm needs a target, --list or --exit"
    [[ "${AGENT_VM_GUEST:-}" != 1 ]] || fail "already inside the guest; omit --vm"
    command -v agent-vm-session >/dev/null || fail "--vm requires agent-vm-session"
    # Reuse this exact package and tailnet domain via the shared Nix store.
    # ControlMaster clients pass file descriptors, so the master must be local.
    program="$(realpath "$0")"
    exec agent-vm-session -- "$program" "$@"
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  --list)
    shift
    [[ "$#" -eq 0 ]] || fail "--list takes no arguments"
    list_sockets
    exit $?
    ;;
  --exit)
    shift
    [[ "$#" -eq 0 ]] || fail "--exit takes no arguments"
    exit_all_sockets
    exit $?
    ;;
  -*)
    fail "unknown option: $1"
    ;;
esac

raw_target="$1"
shift

if [[ "$raw_target" == *@* ]]; then
  user="${raw_target%%@*}"
  host="${raw_target#*@}"
  [[ "$host" != *@* ]] || fail "invalid target '$raw_target'"
else
  user="$(id -un)"
  host="$raw_target"
fi

host="${host%.}"
host="${host,,}"
if [[ -n "${TAILNET_DOMAIN:-}" ]]; then
  domain_lower="${TAILNET_DOMAIN%.}"
  domain_lower="${domain_lower,,}"
  if [[ "$host" == *."$domain_lower" ]]; then
    host="${host%."$domain_lower"}"
  fi
fi

validate_user "$user" || fail "invalid username '$user'"
validate_host "$host" || fail "invalid hostname '$host' (expected a short tailnet hostname without domain)"

sock="$sock_dir/${host}_${user}.sock"

if [[ -e "$sock" && ! -S "$sock" ]]; then
  printf 'ts-sock: %s exists and is not a socket; refusing to overwrite or remove it\n' "$sock" >&2
  exit 1
fi

if [[ -S "$sock" ]]; then
  target="$(format_target "$user" "$host")"
  close_socket "$sock" "$target"
  exit $?
fi

if [[ -z "${TAILNET_DOMAIN:-}" ]]; then
  fail "no tailnet domain configured"
fi

fqdn="${host}.${TAILNET_DOMAIN}"
mkdir -p "$sock_dir"
chmod 700 "$sock_dir"
printf 'Opening socket: %s (%s@%s)...\n' "$sock" "$user" "$fqdn" >&2

rc=0
ssh -M -S "$sock" -fN -o ControlPersist=no "$@" \
  -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ConnectTimeout=10 \
  "${user}@${fqdn}" || rc=$?

if [[ "$rc" -ne 0 ]]; then
  if [[ -S "$sock" ]]; then
    check_socket "$sock"
    if [[ "$CHECK_RC" -ne 0 ]]; then
      rm -f -- "$sock" || true
    fi
  fi
  printf 'ts-sock: failed to open socket %s (%s@%s)\n' "$sock" "$user" "$fqdn" >&2
  exit "$rc"
fi

printf 'Opened socket: %s (%s@%s)\n' "$sock" "$user" "$fqdn"
