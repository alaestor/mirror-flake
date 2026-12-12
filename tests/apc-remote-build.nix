{ inputs, pkgs, ... }:
let
  lib = inputs.nixpkgs.lib;
  apcConfig = inputs.self.nixosConfigurations.apc.config;
  nixPkg = apcConfig.nix.package;
  keys = apcConfig.users.users.nixremote.openssh.authorizedKeys.keys;
  keyEntry =
    assert builtins.length keys == 1;
    builtins.head keys;
  keyMatch = builtins.match ''^command="([^"]+)",restrict ssh-.*$'' keyEntry;
  serveScript =
    assert keyMatch != null;
    builtins.appendContext (builtins.head keyMatch) (builtins.getContext keyEntry);

  tailnetSuffix = inputs.self.fleet.tailnets."0x04cc".dnsSuffix;
  builderSshPort = toString inputs.self.fleet.ports.apc.ssh;
  noblesseExtraOptions = inputs.self.nixOnDroidConfigurations.noblesse.config.nix.extraOptions;
  expectedBuilderPrefix = "builders = ssh-ng://nixremote@apc.${tailnetSuffix}:${builderSshPort} ";
  hasExpectedBuilder = lib.hasInfix expectedBuilderPrefix noblesseExtraOptions;
in
assert hasExpectedBuilder;
pkgs.runCommand "apc-remote-build-test" {
  nativeBuildInputs = [ nixPkg ];
} ''
  set -euo pipefail

  export NIX_STORE_DIR="$TMPDIR/store"
  export NIX_STATE_DIR="$TMPDIR/state"
  export NIX_LOG_DIR="$TMPDIR/log"
  export NIX_REMOTE=local
  mkdir -p "$TMPDIR/bin"

  cat > "$TMPDIR/bin/ssh" <<'EOF'
  #!${pkgs.runtimeShell}
  while [ $# -gt 0 ]; do
    case "$1" in
      --) shift; break ;;
      -oLocalCommand=*) echo started; shift ;;
      *) shift ;;
    esac
  done
  export SSH_ORIGINAL_COMMAND="$*"
  exec "${serveScript}"
  EOF
  chmod +x "$TMPDIR/bin/ssh"

  # Positive: both ssh-ng:// and legacy ssh:// complete a real Nix store handshake.
  ssh_ng_out=$(PATH="$TMPDIR/bin:$PATH" nix --extra-experimental-features nix-command \
    store info --store ssh-ng://nixremote@fixture 2>&1)
  printf '%s\n' "$ssh_ng_out" | grep -F "Store URL: ssh-ng://nixremote@fixture"
  printf '%s\n' "$ssh_ng_out" | grep -F "Version:"

  ssh_out=$(PATH="$TMPDIR/bin:$PATH" nix --extra-experimental-features nix-command \
    store info --store ssh://nixremote@fixture 2>&1)
  printf '%s\n' "$ssh_out" | grep -F "Store URL: ssh://nixremote@fixture"

  # Positive: read-only legacy serve reaches nix-store (EOF on /dev/null, not disallowed).
  set +e
  ro_out=$(SSH_ORIGINAL_COMMAND="nix-store --serve" "${serveScript}" </dev/null 2>&1)
  ro_rc=$?
  set -e
  if [ "$ro_rc" -eq 0 ] || printf '%s' "$ro_out" | grep -Fq "disallowed command"; then
    echo "unexpected nix-store --serve result (rc=$ro_rc): $ro_out" >&2
    exit 1
  fi

  # Negative: empty, unset, shell, injection, and extra-argument commands are refused.
  check_refused() {
    local label="$1"
    local out rc
    set +e
    if [ "$label" = "<unset>" ]; then
      out=$(env -u SSH_ORIGINAL_COMMAND "${serveScript}" </dev/null 2>&1)
    else
      out=$(SSH_ORIGINAL_COMMAND="$label" "${serveScript}" </dev/null 2>&1)
    fi
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
      echo "expected refusal for [$label], got rc=0: $out" >&2
      exit 1
    fi
    if ! printf '%s' "$out" | grep -Fq "disallowed command"; then
      echo "expected 'disallowed command' for [$label], got: $out" >&2
      exit 1
    fi
  }

  check_refused "<unset>"
  check_refused ""
  check_refused "id"
  check_refused "sh -c whoami"
  check_refused "nix-daemon --stdio; id"
  check_refused "nix-store --serve --write --extra"

  touch "$out"
''
