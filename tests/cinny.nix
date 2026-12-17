{ inputs, pkgs, system }:
let
  harness = import ./lib/serve-contract.nix { inherit inputs system; };
  enabled = harness.evaluate [
    inputs.self.modules.nixos.serve-cinny
    { serve.cinny = { enable = true; homeserver = "restricted.example.test"; }; }
  ];
in
pkgs.runCommand "cinny-artifact-test" { nativeBuildInputs = [ pkgs.jq ]; } ''
  test -s ${enabled.serve.cinny.package}/index.html
  jq --exit-status --arg homeserver restricted.example.test '
    .defaultHomeserver == 0
    and .homeserverList == [$homeserver]
    and .allowCustomHomeservers == false
    and .featuredCommunities.servers == [$homeserver]
  ' ${enabled.serve.cinny.package}/config.json
  touch "$out"
''
