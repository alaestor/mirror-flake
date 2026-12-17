{ pkgs, data ? null, ... }:
let
  lib = pkgs.lib;
  fallbackTsSock =
    if data != null then
      (import (data.path "features/standard-terminal/scripts/ts-sock.nix") {
        inherit pkgs;
        tailnetDomain = null;
      }).package
    else
      null;
  fallbackLookup =
    if fallbackTsSock != null then ''
      if [[ -z "$ts_sock_bin" ]]; then
        ts_sock_bin=${lib.escapeShellArg (lib.getExe fallbackTsSock)}
      fi
    '' else ''
      if [[ -z "$ts_sock_bin" ]]; then
        printf 'ts: ts-sock command not found\n' >&2
        exit 1
      fi
    '';
in
{
  description = "List active tailnet SSH control sockets for remote access";
  command = pkgs.writeShellApplication {
    name = "agent-directive-ts";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      if [[ -n "''${1:-}" ]]; then
        printf 'ts takes no arguments\n' >&2
        exit 2
      fi

      ts_sock_bin="$(command -v ts-sock 2>/dev/null || true)"
      if [[ -z "$ts_sock_bin" && -x "$HOME/.nix-profile/bin/ts-sock" ]]; then
        ts_sock_bin="$HOME/.nix-profile/bin/ts-sock"
      fi
      ${fallbackLookup}

      stderr_file="$(mktemp)"
      trap 'rm -f -- "$stderr_file"' EXIT

      rc=0
      sockets="$("$ts_sock_bin" --list 2>"$stderr_file")" || rc=$?
      if [[ "$rc" -ne 0 ]]; then
        cat -- "$stderr_file" >&2
        exit "$rc"
      fi

      if [[ -z "$sockets" ]]; then
        if [[ -s "$stderr_file" ]]; then
          cat -- "$stderr_file" >&2
        fi
        if [[ "''${AGENT_VM_GUEST:-}" == 1 ]]; then
          printf 'On the host, open a guest socket with: ts-sock --vm [user@]<host>\n' >&2
        else
          printf 'Open a socket with: ts-sock [user@]<host>\n' >&2
        fi
        exit 1
      fi

      count=0
      while IFS= read -r line; do
        [[ -n "$line" ]] && count=$((count + 1))
      done <<< "$sockets"

      if [[ -s "$stderr_file" ]]; then
        cat -- "$stderr_file" >&2
      fi
      printf 'Loaded %d active tailnet SSH socket(s).\n' "$count" >&2

      cat <<'HEADER'
      Active tailnet SSH ControlMaster sockets (created with `ts-sock`):

      HEADER
      while IFS= read -r line; do
        [[ -n "$line" ]] && printf -- '- %s\n' "$line"
      done <<< "$sockets"
      cat <<'FOOTER'

      Each path is an already-authenticated OpenSSH multiplexing control socket for the indicated `<user>@<host>` tailnet target. Reuse a socket to run remote commands without re-authenticating:

      ```sh
      ssh -S <socket-path> -o ControlMaster=no -o BatchMode=yes <target> -- <command>
      ```

      Keep `-o ControlMaster=no -o BatchMode=yes` so commands fail fast instead of hanging on interactive authentication if a socket closes. Do not close or remove these sockets (`-O exit` or `ts-sock`) unless explicitly asked.
      FOOTER
    '';
  };
}
