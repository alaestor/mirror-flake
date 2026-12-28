{ inputs, pkgs, system }:
let
  fixture = (inputs.nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      inputs.self.modules.nixos.serve-stream
      {
        serve.stream = {
          enable = true;
          keysFile = "/run/secrets/fixture";
          port = 18089;
          signalingPort = 18889;
          apiPort = 19997;
          mediaPort = 18189;
        };
      }
    ];
  }).config.systemd.services.stream.serviceConfig;
in
pkgs.runCommand "stream-runtime" {
  nativeBuildInputs = [ pkgs.nodejs ];
  CHROME = "${pkgs.chromium}/bin/chromium";
  FONTCONFIG_FILE = pkgs.makeFontsConf { fontDirectories = [ pkgs.dejavu_fonts ]; };
} ''
  export TEST_TOKEN=0123456789abcdef0123456789abcdef
  digest=$(printf '%s' "$TEST_TOKEN" | sha512sum | cut -d ' ' -f1)
  printf '{"keys":{"test":"%s"}}' "$digest" > keys
  ${builtins.replaceStrings ["%d/keys"] ["keys"] fixture.ExecStart} &
  server=$!
  trap 'kill "$server" || true' EXIT
  timeout 70 node ${./lib/stream-runtime.mjs}
  touch "$out"
''
