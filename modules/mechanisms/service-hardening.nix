/**
  Check the merged NixOS sandbox settings of explicitly enrolled systemd units.
  Workload modules own the sandbox; this module does not add unit directives.
*/
{ ... }:
{
  flake.modules.nixos.service-hardening =
    { config, lib, ... }:
    let
      # NixOS accepts a scalar or repeated directives for capability sets.
      words = value:
        lib.filter (word: word != "") (lib.concatMap (lib.splitString " ") (lib.toList value));
      yes = value: builtins.elem value [ true "yes" ];

      checks = unit: cfg: {
        User =
          if cfg ? User then
            !(builtins.elem cfg.User [ "" "root" "0" 0 ])
          else
            yes (cfg.DynamicUser or false);
        NoNewPrivileges = yes (cfg.NoNewPrivileges or false);
        CapabilityBoundingSet =
          cfg ? CapabilityBoundingSet
          && lib.toList cfg.CapabilityBoundingSet != [ ]
          && builtins.all (cap: builtins.elem cap unit.allowedCapabilities) (words cfg.CapabilityBoundingSet);
        AmbientCapabilities =
          builtins.all (cap: builtins.elem cap unit.allowedCapabilities) (words (cfg.AmbientCapabilities or ""));
        ProtectSystem = (cfg.ProtectSystem or null) == "strict";
        ProtectHome = yes (cfg.ProtectHome or false) || (cfg.ProtectHome or null) == "tmpfs";
        PrivateTmp = yes (cfg.PrivateTmp or false) || (cfg.PrivateTmp or null) == "disconnected";
        PrivateDevices =
          yes (cfg.PrivateDevices or false) || builtins.elem (cfg.DevicePolicy or null) [ "closed" "strict" ];
        ProtectKernelModules = yes (cfg.ProtectKernelModules or false);
        ProtectKernelTunables = yes (cfg.ProtectKernelTunables or false);
        ProtectControlGroups = yes (cfg.ProtectControlGroups or false);
        RestrictSUIDSGID = yes (cfg.RestrictSUIDSGID or false);
        RestrictAddressFamilies =
          let families = words (cfg.RestrictAddressFamilies or "");
          in families != [ ] && builtins.all (lib.hasPrefix "AF_") families;
        MemoryDenyWriteExecute = yes (cfg.MemoryDenyWriteExecute or false);
      };
    in
    {
      key = "flake.modules.nixos.service-hardening";

      options.serviceHardening.units = lib.mkOption {
        default = { };
        description = "System service names, without .service, whose merged NixOS settings must pass sandbox checks.";
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            allowedCapabilities = lib.mkOption {
              type = lib.types.listOf (lib.types.strMatching "CAP_[A-Z0-9_]+");
              default = [ ];
              description = "Capabilities permitted in this unit's bounding and ambient sets.";
            };
            exceptions = lib.mkOption {
              type = lib.types.attrsOf lib.types.nonEmptyStr;
              default = { };
              description = "Baseline checks this unit cannot meet, keyed by check name, with a reason for each.";
            };
          };
        });
      };

      config.assertions = lib.concatLists (lib.mapAttrsToList (name: policy:
        let
          unit = config.systemd.services.${name} or null;
          active = unit != null && unit.enable;
          results = checks policy (if active then unit.serviceConfig else { });
          missing = lib.filter (key: !results.${key} && !(policy.exceptions ? ${key})) (builtins.attrNames results);
          unknown = lib.filter (key: !(results ? ${key})) (builtins.attrNames policy.exceptions);
        in
        [
          {
            assertion = active;
            message = "serviceHardening: ${name}.service is enrolled but missing or disabled";
          }
          {
            assertion = !active || missing == [ ];
            message = "serviceHardening: ${name}.service fails sandbox checks: ${lib.concatStringsSep ", " missing}";
          }
          {
            assertion = unknown == [ ];
            message = "serviceHardening: ${name}.service has unknown exceptions: ${lib.concatStringsSep ", " unknown}";
          }
        ]
      ) config.serviceHardening.units);
    };
}
