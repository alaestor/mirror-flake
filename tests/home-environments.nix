{
  inputs,
  pkgs,
  system,
}:
let
  hostName = "home-environment-fixture";
  integratedOnlyHostName = "integrated-only-fixture";
  missingStateVersionHostName = "missing-state-version-fixture";
  stateVersion = "24.11";
  integratedUsername = "integrated-user";
  standaloneUsername = "standalone-user";
  serviceUsername = "fixture-service";

  # A fresh import of the same nixpkgs revision cannot supply this package.
  hostPackages = {
    nixpkgs.overlays = [
      (_: prev: { hostOnlyMarker = prev.writeText "host-only-marker" "fixture"; })
    ];
  };

  attachedModule =
    { lib, pkgs, ... }:
    {
      options.test.attached = lib.mkOption {
        type = lib.types.str;
        readOnly = true;
      };

      config = {
        test.attached = "explicit-module";
        home.packages = [ pkgs.hostOnlyMarker ];
      };
    };

  featureModule =
    { config, lib, ... }:
    {
      options.test.feature = lib.mkOption {
        type = lib.types.str;
        readOnly = true;
      };

      config.test.feature = "contributed-by-${config.userEnvironment.hostName}";
    };

  fixture = inputs.flake-parts.lib.mkFlake { inherit inputs; } {
    imports = [ ../modules/host-plumbing/registry.nix ];

    host.${hostName} = {
      inherit system stateVersion;
      nixpkgs = inputs.unstable-nixpkgs;
      description = "Home environment registry test fixture.";
      primaryUser = integratedUsername;

      modules = [
        hostPackages
        ({ lib, ... }: {
          system.stateVersion = lib.mkDefault "23.11";
          nix.settings.experimental-features = [ "fetch-closure" ];
          userEnvironment.sharedModules = [ featureModule ];

          users = {
            groups.${serviceUsername} = { };
            users.${serviceUsername} = {
              isSystemUser = true;
              group = serviceUsername;
            };
          };
        })
      ];

      userEnvironment = {
        ${integratedUsername} = {
          mode = "integrated";
          modules = [ attachedModule ];
        };
        ${standaloneUsername} = {
          mode = "standalone";
          modules = [ attachedModule ];
        };
      };
    };

  };

  integratedOnlyFixture = inputs.flake-parts.lib.mkFlake { inherit inputs; } {
    imports = [ ../modules/host-plumbing/registry.nix ];

    host.${integratedOnlyHostName} = {
      inherit system stateVersion;
      nixpkgs = inputs.unstable-nixpkgs;
      description = "Integrated-only Home environment registry test fixture.";
      primaryUser = integratedUsername;
      modules = [ hostPackages { system.stateVersion = "25.05"; } ];
      userEnvironment.${integratedUsername} = {
        mode = "integrated";
        modules = [ attachedModule ];
      };
    };
  };

  missingStateVersionFixture = inputs.flake-parts.lib.mkFlake { inherit inputs; } {
    imports = [ ../modules/host-plumbing/registry.nix ];

    host.${missingStateVersionHostName} = {
      inherit system;
      nixpkgs = inputs.unstable-nixpkgs;
      description = "Fixture that must reject an omitted host state version.";
      primaryUser = integratedUsername;
      modules = [ ];
    };
  };

  nixosConfig = fixture.nixosConfigurations.${hostName}.config;
  marker = fixture.nixosConfigurations.${hostName}.pkgs.hostOnlyMarker;
  integrated = nixosConfig.home-manager.users.${integratedUsername};
  standalone = fixture.homeConfigurations."${standaloneUsername}@${hostName}".config;
  integratedOnlyPackages =
    integratedOnlyFixture.nixosConfigurations.${integratedOnlyHostName}.config.environment.systemPackages;
  integratedOnlyStateVersion =
    integratedOnlyFixture.nixosConfigurations.${integratedOnlyHostName}.config.system.stateVersion;
  missingStateVersion = builtins.tryEval (
    missingStateVersionFixture.nixosConfigurations.${missingStateVersionHostName}.config.hostIdentity.stateVersion
  );

  expectedFeature = "contributed-by-${hostName}";
  homeManagerPackage = inputs.unstable-home-manager.packages.${system}.home-manager;
  hasPackage = package: packages: builtins.any (candidate: candidate.drvPath == package.drvPath) packages;

  assertions = [
    {
      assertion = !missingStateVersion.success;
      message = "host declarations may not omit stateVersion";
    }
    {
      assertion = nixosConfig.system.stateVersion == stateVersion;
      message = "a profile default overrode the host system state version";
    }
    {
      assertion = integratedOnlyStateVersion == "25.05";
      message = "an explicit system state version could not override the host baseline";
    }
    {
      assertion = builtins.all (flag: builtins.elem flag nixosConfig.nix.settings.experimental-features) [
        "nix-command"
        "flakes"
        "fetch-closure"
      ];
      message = "host Nix experimental features did not compose with the global baseline";
    }
    {
      assertion = integrated.userEnvironment == {
        inherit hostName;
        hasGui = false;
        username = integratedUsername;
      };
      message = "integrated identity differs from its host attachment";
    }
    {
      assertion = standalone.userEnvironment == {
        inherit hostName;
        hasGui = false;
        username = standaloneUsername;
      };
      message = "standalone identity differs from its host attachment";
    }
    {
      assertion = integrated.test.feature == expectedFeature;
      message = "integrated environment missed its host feature contribution";
    }
    {
      assertion = standalone.test.feature == expectedFeature;
      message = "standalone environment missed its host feature contribution";
    }
    {
      assertion = integrated.test.attached == "explicit-module"
        && standalone.test.attached == "explicit-module";
      message = "activation modes evaluated the explicit module differently";
    }
    {
      assertion = integrated.home.stateVersion == stateVersion;
      message = "integrated environment did not inherit the host state version";
    }
    {
      assertion = standalone.home.stateVersion == stateVersion;
      message = "standalone environment did not inherit the host state version";
    }
    {
      assertion = integrated.home.homeDirectory == "/home/${integratedUsername}";
      message = "integrated environment did not receive its default home directory";
    }
    {
      assertion = standalone.home.homeDirectory == "/home/${standaloneUsername}";
      message = "standalone environment did not receive its default home directory";
    }
    {
      assertion = hasPackage marker integrated.home.packages
        && hasPackage marker standalone.home.packages;
      message = "activation modes did not install the attached module's package from the host package set";
    }
    {
      assertion = !(builtins.hasAttr serviceUsername nixosConfig.home-manager.users);
      message = "host feature contributions leaked into an unmanaged service account";
    }
    {
      assertion = !(builtins.hasAttr "${integratedUsername}@${hostName}" fixture.homeConfigurations);
      message = "integrated attachment unexpectedly produced a standalone output";
    }
    {
      assertion = hasPackage homeManagerPackage nixosConfig.environment.systemPackages;
      message = "standalone attachment did not install its selected Home Manager CLI";
    }
    {
      assertion = !(hasPackage homeManagerPackage integratedOnlyPackages);
      message = "Home Manager CLI was installed without a standalone attachment";
    }
  ];

  failures = map (result: result.message) (
    builtins.filter (result: !result.assertion) assertions
  );
in
assert pkgs.lib.assertMsg (failures == [ ])
  "home-environments:\n${builtins.concatStringsSep "\n" failures}";
pkgs.runCommand "home-environments-test" { } ''touch "$out"''
