# Verifies that Nix-on-Droid's user-level nix.conf override preserves Nix's
# normal network defaults when `haveInternet()` returns false (which happens on
# Android/proot due to restricted `getifaddrs()`, and naturally in the offline
# Nix build sandbox).
{ inputs, pkgs, ... }:
let
  noblesse = inputs.self.nixOnDroidConfigurations.noblesse.config;
  systemNixConf = pkgs.writeText "noblesse-system-nix.conf"
    (builtins.unsafeDiscardStringContext noblesse.environment.etc."nix/nix.conf".text);
  userNixConf = pkgs.writeText "noblesse-user-nix.conf"
    noblesse.home-manager.config.xdg.configFile."nix/nix.conf".text;
in
pkgs.runCommand "droid-nix-offline-override" {
  nativeBuildInputs = [ pkgs.nix ];
} ''
  set -euo pipefail

  export NIX_CONF_DIR="$TMPDIR/etc-nix"
  mkdir -p "$NIX_CONF_DIR"
  cp ${systemNixConf} "$NIX_CONF_DIR/nix.conf"
  unset NIX_CONFIG NIX_USER_CONF_FILES XDG_CONFIG_HOME

  # Control: without the user config, Nix's offline fallback degrades settings.
  export HOME="$TMPDIR/home-without-user-conf"
  mkdir -p "$HOME"
  nix config show > without.out 2> without.err
  grep -Fq "you don't have Internet access" without.err
  grep -Fxq "substitute = false" without.out
  grep -Fxq "connect-timeout = 1" without.out

  # With noblesse's Home Manager xdg.configFile."nix/nix.conf" installed under
  # $HOME/.config/nix/nix.conf (even with XDG_CONFIG_HOME unset), all five
  # settings keep their normal values despite the false-offline warning.
  export HOME="$TMPDIR/home-with-user-conf"
  mkdir -p "$HOME/.config/nix"
  cp ${userNixConf} "$HOME/.config/nix/nix.conf"
  nix config show > with.out 2> with.err
  grep -Fq "you don't have Internet access" with.err
  grep -Fxq "substitute = true" with.out
  grep -Fxq "connect-timeout = 15" with.out
  grep -Eq '^(download-attempts|filetransfer-retry-attempts) = 5$' with.out
  grep -Fxq "tarball-ttl = 3600" with.out
  grep -Fxq "narinfo-cache-meta-ttl = 604800" with.out

  # Explicit CLI overrides still take precedence over the user config.
  nix --option substitute false config show > cli.out 2> cli.err
  grep -Fxq "substitute = false" cli.out

  touch "$out"
''
