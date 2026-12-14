{ inputs, pkgs, ... }:
let
  domain = "tailnet.example.test";

  makeTsSock =
    packages: tailnetDomain:
    (import (inputs.self.data.path "features/standard-terminal/scripts/ts-sock.nix") {
      pkgs = packages;
      inherit tailnetDomain;
    }).package;

  fakeSsh = pkgs.writers.writePython3Bin "ssh" { flakeIgnore = [ "E501" ]; } (
    builtins.readFile ./ts-sock/fake_ssh.py
  );

  directivesPackage = inputs.self.lib.agents.directives pkgs;
in
pkgs.runCommand "ts-sock-tests" {
  nativeBuildInputs = [
    pkgs.openssh
    pkgs.python3
  ];
  TS_SOCK_REAL = "${makeTsSock pkgs domain}/bin/ts-sock";
  TS_SOCK_STUB = "${makeTsSock (pkgs // { openssh = fakeSsh; }) domain}/bin/ts-sock";
  TS_SOCK_NO_DOMAIN = "${makeTsSock (pkgs // { openssh = fakeSsh; }) null}/bin/ts-sock";
  AGENT_DIRECTIVES = pkgs.lib.getExe directivesPackage;
  NSS_WRAPPER_LIB = "${pkgs.nss_wrapper}/lib/libnss_wrapper.so";
} ''
  python3 ${inputs.self}/tests/ts-sock/test_ts_sock.py
  touch "$out"
''
