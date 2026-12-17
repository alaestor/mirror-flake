{ inputs, pkgs, system }:
let
  inherit (pkgs) lib;
  inherit (import ./lib/cache-fixture.nix { inherit inputs pkgs system; }) cache;
  cacheWithKey = cache { };
in
pkgs.runCommand "nix-serve-cli"
  {
    nativeBuildInputs = [ pkgs.curl ];
  }
  ''
    # Exercise the selected implementation with the NixOS module's CLI syntax.
    # A dummy store keeps this independent of the build machine's daemon/keys.
    export NIX_REMOTE=dummy://
    ${lib.getExe cacheWithKey.services.nix-serve.package} --listen 127.0.0.1:15000 > server.log 2>&1 &
    server_pid=$!
    trap 'kill "$server_pid" 2>/dev/null || true; wait "$server_pid" || true' EXIT
    if ! curl --fail --silent --show-error --noproxy '*' \
      --retry 10 --retry-connrefused --retry-delay 1 --retry-max-time 15 --max-time 2 \
      http://127.0.0.1:15000/nix-cache-info > cache-info; then
      cat server.log >&2
      exit 1
    fi
    grep -Fx 'StoreDir: ${builtins.storeDir}' cache-info
    grep -Fx 'WantMassQuery: 1' cache-info
    touch "$out"
  ''
