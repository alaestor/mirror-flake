{ inputs, pkgs, ... }:
let
  script = name: (import (inputs.self.data.path "features/standard-terminal/scripts/${name}.nix") {
    inherit pkgs;
  }).package;
in
pkgs.runCommand "keygen-tests" {
  nativeBuildInputs = [ pkgs.python3 (script "keygen") (script "pw") ];
} ''
  python3 ${./lib/test_keygen.py}
  touch "$out"
''
