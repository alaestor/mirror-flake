usage() {
  echo 'Usage: tun <profile> {start|stop|status} | tun status' >&2
  echo "Profiles: ${profiles[*]}" >&2
  exit 2
}

select_tunnel() {
  select_profile "$1"
  ssh_args=(-S "$HOME/.ssh/tun-$1.sock" -p "$ssh_port")
}

running() {
  ssh "${ssh_args[@]}" -O check "$target" >/dev/null 2>&1
}

if [[ $# == 1 && $1 == status ]]; then
  for name in "${profiles[@]}"; do
    select_tunnel "$name"
    if running; then state=open; else state=closed; fi
    echo "$name: $state (127.0.0.1:$port via $target)"
  done
  exit 0
fi

[[ $# == 2 ]] || usage
select_tunnel "$1"
case "$2" in
  start)
    if ! running; then
      ssh "${ssh_args[@]}" -MfNT -a -x \
        -o ControlPersist=no -o ExitOnForwardFailure=yes \
        -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
        -o StrictHostKeyChecking=yes \
        -L "127.0.0.1:$port:127.0.0.1:$port" "$target"
    fi
    echo "$1: open (127.0.0.1:$port via $target)"
    ;;
  stop)   exec ssh "${ssh_args[@]}" -O exit "$target" ;;
  status) exec ssh "${ssh_args[@]}" -O check "$target" ;;
  *) usage ;;
esac
