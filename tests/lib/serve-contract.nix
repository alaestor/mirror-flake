{ inputs, system }:
let
  lib = inputs.nixpkgs.lib;
  evaluate = modules: (lib.nixosSystem { inherit system modules; }).config;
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
      disabled = evaluate [ module ];
      enabled = evaluate [ module { serve.${name} = { enable = true; } // enabledConfig; } ];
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
        assertion = disabled.networking.firewall.allowedTCPPorts == [ ];
        message = "serve-${name} opens public TCP ingress while disabled";
      }
      {
        assertion = disabled.networking.firewall.allowedUDPPorts == [ ];
        message = "serve-${name} opens public UDP ingress while disabled";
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
        assertion = enabled.networking.firewall.allowedTCPPorts == [ ];
        message = "serve-${name} independently opens public TCP ingress";
      }
      {
        assertion = enabled.networking.firewall.allowedUDPPorts == [ ];
        message = "serve-${name} independently opens public UDP ingress";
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
