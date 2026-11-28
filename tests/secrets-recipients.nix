{ inputs, pkgs, ... }:
let
  inherit (inputs) self;
  inherit (pkgs) lib;
  inherit (self.data.vars) identities sshHostPublicKeys;
  rules = import "${self}/secrets/secrets.nix";
  prefix = "${self}/secrets/";
  hosts = removeAttrs self.nixosConfigurations [ "cryptid" "agent-vm-smoke-test" ];

  # Check the declared recipient policy, not ciphertext or private keys.
  failures = lib.flatten (lib.mapAttrsToList (host: system:
    lib.mapAttrsToList (name: secret:
      let
        file = toString secret.file;
        subpath = builtins.unsafeDiscardStringContext (lib.removePrefix prefix file);
        recipients = rules.${subpath}.publicKeys or [ ];
        hostKey = sshHostPublicKeys.${host} or null;
      in
      lib.optional (
        secret.enable && lib.hasPrefix prefix file && (
          hostKey == null
          || !(builtins.elem hostKey recipients)
          || !(lib.all (key: builtins.elem key recipients) identities.administrative.age-keys)
        )
      ) "${host}: ${name} (${subpath}) must include the host and administrative recipients"
    ) (system.config.age.secrets or { })
  ) hosts);
in
pkgs.runCommand "secrets-recipients-test" {
  passAsFile = [ "failureReport" ];
  failureReport = lib.concatStringsSep "\n" failures;
} ''
  if [[ -s "$failureReportPath" ]]; then
    cat "$failureReportPath" >&2
    exit 1
  fi
  touch "$out"
''
