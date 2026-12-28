{ inputs, pkgs, system }:
let
  command = import ./lib/stream-fixture.nix { inherit inputs system; keys = "keys"; };
in
pkgs.runCommand "stream-runtime" {
  nativeBuildInputs = [ pkgs.nodejs pkgs.procps ];
  CHROME = "${pkgs.chromium}/bin/chromium";
  FONTCONFIG_FILE = pkgs.makeFontsConf { fontDirectories = [ pkgs.dejavu_fonts ]; };
} ''
  export TEST_TOKEN=0123456789abcdef0123456789abcdef
  digest=$(printf '%s' "$TEST_TOKEN" | sha512sum | cut -d ' ' -f1)
  printf '{"keys":{"test":"%s"}}' "$digest" > keys
  ${command} >relay.log 2>&1 &
  server=$!
  trap 'kill "$server" || true; cat relay.log' EXIT
  timeout 70 node ${./lib/stream-runtime.mjs}
  relay=$(pgrep -P "$server" -x mediamtx)
  kill "$server"
  wait "$server"
  trap - EXIT
  if kill -0 "$relay" 2>/dev/null; then
    echo "MediaMTX survived preview shutdown" >&2
    exit 1
  fi
  touch "$out"
''
