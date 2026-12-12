# Removal check and regression test for the Nix-on-Droid offline-fallback
# workaround: upstream Nix or nix-on-droid stopping network degradation in this
# offline fixture is good news and deliberately fails the build to prompt
# cleanup. See docs/hosts-and-homes.md, "Offline-fallback workaround removal
# check", for the distinction between that signal, a PRoot-only fix on-device,
# and a broken configured environment.
{ inputs, pkgs, system }:
let
  androidPkgs = import inputs.android-nixpkgs {
    system = "aarch64-linux";
    overlays = [ inputs.nix-on-droid.overlays.default ];
  };
  # Run the exact Nix release pinned for Nix-on-Droid, built natively for the
  # check host so changes in Android's Nix pin surface immediately.
  androidNix = (import inputs.android-nixpkgs { inherit system; }).nix;
  upstream = inputs.nix-on-droid.lib.nixOnDroidConfiguration {
    pkgs = androidPkgs;
    bootstrapSystem = system;
    modules = [
      {
        system.stateVersion = "24.05";
        user.uid = 10000;
        user.gid = 10000;
      }
    ];
  };
  configured = inputs.self.nixOnDroidConfigurations.noblesse;

  session = name: evaluated: pkgs.writeText "${name}-session.sh" (
    builtins.replaceStrings
      [ evaluated.config.user.home ]
      [ "\${DROID_TEST_HOME}" ]
      (builtins.unsafeDiscardStringContext evaluated.config.build.sessionInit.text)
  );
  systemNixConf = name: evaluated: pkgs.writeText "${name}-system-nix.conf"
    (builtins.unsafeDiscardStringContext evaluated.config.environment.etc."nix/nix.conf".text);
  userNixConf = pkgs.writeText "configured-user-nix.conf"
    configured.config.home-manager.config.xdg.configFile."nix/nix.conf".text;
in
pkgs.runCommand "droid-nix-offline-override" {
  nativeBuildInputs = [ androidNix ];
} ''
  set -euo pipefail

  run_scenario() {
    local scenario="$1"
    local session_script="$2"
    local sys_conf="$3"
    local user_conf="$4"

    export DROID_TEST_HOME="$TMPDIR/$scenario/home"
    export HOME="$DROID_TEST_HOME"
    export NIX_CONF_DIR="$TMPDIR/$scenario/etc-nix"
    mkdir -p "$HOME/.nix-profile/etc/profile.d" "$NIX_CONF_DIR"
    touch "$HOME/.nix-profile/etc/profile.d/nix.sh"
    cp "$sys_conf" "$NIX_CONF_DIR/nix.conf"
    if [ -n "$user_conf" ]; then
      mkdir -p "$HOME/.config/nix"
      cp "$user_conf" "$HOME/.config/nix/nix.conf"
    fi

    ${pkgs.bash}/bin/bash --noprofile --norc -e -c '
      unset NIX_CONFIG NIX_USER_CONF_FILES XDG_CONFIG_HOME __NOD_SESS_INIT_SOURCED
      source "$1"
      set -euo pipefail
      if ! nix --extra-experimental-features nix-command config show > "$2" 2> "$3"; then
        echo "nix config show failed for scenario $4:" >&2
        cat "$3" >&2
        exit 1
      fi
    ' _ "$session_script" "$TMPDIR/$scenario.out" "$TMPDIR/$scenario.err" "$scenario"
  }

  # Removal check: vanilla nix-on-droid without our user-level nix.conf.
  # In the offline Nix build sandbox, getifaddrs() exposes only loopback,
  # matching Android/PRoot where restricted netlink returns no active
  # non-loopback interfaces.
  run_scenario upstream ${session "upstream" upstream} ${systemNixConf "upstream" upstream} ""
  if ! grep -Fq "you don't have Internet access" "$TMPDIR/upstream.err" \
     || ! grep -Fxq "substitute = false" "$TMPDIR/upstream.out" \
     || ! grep -Fxq "connect-timeout = 1" "$TMPDIR/upstream.out"; then
    cat >&2 <<'MESSAGE'
GOOD NEWS: upstream Nix or nix-on-droid no longer degrades network settings
under the offline-fallback fixture without our user nix.conf workaround.
This intentional check failure is a cleanup reminder, not a runtime regression.
Verify on-device (`nix config show` without ~/.config/nix/nix.conf) that
substitution and normal timeouts hold. Once confirmed, remove the
xdg.configFile."nix/nix.conf" workaround from
modules/host-plumbing/global-config.nix, retire
tests/droid-nix-offline-override.nix, and update docs/hosts-and-homes.md.
Do not preserve an obsolete workaround just to make this check pass.
Observed stderr:
MESSAGE
    cat "$TMPDIR/upstream.err" >&2
    echo "Observed network settings:" >&2
    grep -E '^(substitute|connect-timeout|download-attempts|filetransfer-retry-attempts|tarball-ttl|narinfo-cache-meta-ttl) =' "$TMPDIR/upstream.out" >&2 || true
    exit 1
  fi

  assert_line() {
    local file="$1"
    local expected="$2"
    if ! grep -Fxq "$expected" "$file"; then
      echo "Expected line not found in $file: $expected" >&2
      echo "Actual matching lines:" >&2
      grep -E '^(substitute|connect-timeout|download-attempts|filetransfer-retry-attempts|tarball-ttl|narinfo-cache-meta-ttl) =' "$file" >&2 || true
      exit 1
    fi
  }

  # Regression check: configured Nix-on-Droid host with Home Manager's
  # xdg.configFile."nix/nix.conf" installed under $HOME/.config/nix/nix.conf
  # (with XDG_CONFIG_HOME unset, matching on-device defaults).
  run_scenario configured ${session "configured" configured} ${systemNixConf "configured" configured} ${userNixConf}
  if grep -Eiq 'unknown setting|deprecated' "$TMPDIR/configured.err"; then
    echo "Configured user nix.conf triggered a Nix setting warning:" >&2
    cat "$TMPDIR/configured.err" >&2
    exit 1
  fi
  assert_line "$TMPDIR/configured.out" "substitute = true"
  assert_line "$TMPDIR/configured.out" "connect-timeout = 15"
  if ! grep -Eq '^(download-attempts|filetransfer-retry-attempts) = 5$' "$TMPDIR/configured.out"; then
    echo "Expected download-attempts/filetransfer-retry-attempts = 5" >&2
    grep -E 'attempts' "$TMPDIR/configured.out" >&2 || true
    exit 1
  fi
  assert_line "$TMPDIR/configured.out" "tarball-ttl = 3600"
  assert_line "$TMPDIR/configured.out" "narinfo-cache-meta-ttl = 604800"

  # Explicit CLI overrides still take precedence over the user config.
  HOME="$TMPDIR/configured/home" \
  NIX_CONF_DIR="$TMPDIR/configured/etc-nix" \
    env -u NIX_CONFIG -u NIX_USER_CONF_FILES -u XDG_CONFIG_HOME \
    nix --option substitute false config show > "$TMPDIR/cli.out" 2> "$TMPDIR/cli.err"
  assert_line "$TMPDIR/cli.out" "substitute = false"

  touch "$out"
''
