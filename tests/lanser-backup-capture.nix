{ inputs, pkgs, ... }:
pkgs.runCommand "lanser-backup-capture-test" { } ''
  export trace="$PWD/trace"
  mkdir mock stage
  cat > mock/systemctl <<'MOCK'
  #!${pkgs.bash}/bin/bash
  printf '%s\n' "$*" >> "$trace"
  if [[ "$1" == is-active ]]; then
    [[ "$3" != headplane.service ]]
  fi
  MOCK
  cat > mock/rsync <<'MOCK'
  #!${pkgs.bash}/bin/bash
  printf 'copy %s\n' "$*" >> "$trace"
  [[ ! ( "$*" == *" /var/lib/forgejo/state /var/lib/forgejo/lfs "* && "''${fail_copy:-}" == 1 ) ]]
  MOCK
  cat > mock/pgrep <<'MOCK'
  #!${pkgs.bash}/bin/bash
  exit "''${forgejo_sessions:-1}"
  MOCK
  cat > mock/runuser <<'MOCK'
  #!${pkgs.bash}/bin/bash
  printf '%s\n' "$*" >> "$trace"
  echo "synthetic SQL"
  MOCK
  chmod +x mock/systemctl mock/rsync mock/pgrep mock/runuser
  export PATH="$PWD/mock:$PATH"
  capture=${inputs.self}/data/utils/lanser-backup/capture.sh

  bash -euo pipefail "$capture" stage /var/lib/forgejo
  grep -Fx 'synthetic SQL' stage/postgres.sql
  grep -Fx 'start headscale.service' "$trace"
  if grep -E '^(stop|start).*headplane.service' "$trace"; then
    echo 'changed a previously inactive service' >&2
    exit 1
  fi

  : > "$trace"
  if fail_copy=1 bash -euo pipefail "$capture" stage /var/lib/forgejo; then
    echo 'reported success after losing the Forgejo copy' >&2
    exit 1
  fi
  grep -Fx 'stop forgejo.service' "$trace"
  test "$(tail -n1 "$trace")" = 'start forgejo.service'

  : > "$trace"
  if forgejo_sessions=0 bash -euo pipefail "$capture" stage /var/lib/forgejo; then
    echo 'reported success with an active Forgejo SSH session' >&2
    exit 1
  fi
  if grep -E '^copy .* /var/lib/forgejo/state /var/lib/forgejo/lfs ' "$trace"; then
    echo 'copied data despite a live Forgejo SSH session' >&2
    exit 1
  fi
  test "$(tail -n1 "$trace")" = 'start forgejo.service'
  touch "$out"
''
