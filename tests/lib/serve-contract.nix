{ inputs, system }:
let
  lib = inputs.nixpkgs.lib;
  evaluate = modules: (lib.nixosSystem { inherit system modules; }).config;
  ports = rules: {
    inherit (rules) allowedTCPPorts allowedUDPPorts allowedTCPPortRanges allowedUDPPortRanges;
  };
  ingress = config:
    let firewall = config.networking.firewall;
    in ports firewall // { interfaces = lib.mapAttrs (_: ports) firewall.interfaces; };
  baseline = ingress (evaluate [ ]);
  hardeningFailures = config: map (a: a.message) (
    builtins.filter (a: !a.assertion && lib.hasPrefix "serviceHardening:" a.message) config.assertions
  );
in
{
  serviceCase =
    {
      name,
      module,
      # No default: each case must say explicitly which config paths flip
      # on when enabled. Artifact-only cases use enabledAssertions instead;
      # an empty list must not silently turn activation tests into no-ops.
      activationPaths,
      hardenedUnits,
      enabledConfig ? { },
      enabledAssertions ? [ ],
    }:
    let
      # Artifacts have no hardening options of their own.
      base = [ module ] ++ lib.optional (activationPaths == [ ]) inputs.self.modules.nixos.service-hardening;
      disabled = evaluate base;
      enabled = evaluate (base ++ [ { serve.${name} = { enable = true; } // enabledConfig; } ]);
      isActive = config: path: lib.attrByPath path false config == true;
    in
    assert lib.assertMsg (activationPaths != [ ] || enabledAssertions != [ ])
      "serve-${name}: define a workload or an enabled artifact assertion";
    [
      {
        assertion = disabled.serve.${name}.enable == false;
        message = "serve-${name} is not disabled by default";
      }
      {
        assertion = ingress disabled == baseline;
        message = "serve-${name} changes firewall openings while disabled";
      }
      {
        assertion = disabled.serviceHardening.units == { };
        message = "serve-${name} enrolls units while disabled";
      }
      {
        assertion = builtins.attrNames enabled.serviceHardening.units == hardenedUnits;
        message = "serve-${name} does not enroll its expected units";
      }
      {
        assertion = ingress enabled == baseline;
        message = "serve-${name} has unexpected firewall openings";
      }
    ]
    ++ map (message: { assertion = false; inherit message; }) (hardeningFailures enabled)
    ++ lib.optionals (activationPaths != [ ]) [
      {
        assertion = builtins.all (path: !isActive disabled path) activationPaths;
        message = "serve-${name} activates a workload while disabled";
      }
      {
        assertion = builtins.all (path: isActive enabled path) activationPaths;
        message = "serve-${name} does not activate its workload when enabled";
      }
    ]
    ++ map (assertion: assertion enabled) enabledAssertions;

  inherit evaluate hardeningFailures;
}
