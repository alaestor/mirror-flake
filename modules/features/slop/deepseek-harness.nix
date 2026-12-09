/**
  DeepSeek Harness (`dsh`) serving its browser UI, wrapped so a session runs
  in the agent VM.

  `ds` boots the configured profile inside the guest and forwards its port back
  out; `ds-native` is the unsandboxed escape hatch, exactly as with `cc` and
  `cx`. Neither takes selectors: the UI is where a model, an effort level, or a
  profile gets chosen, so a command line that duplicated those choices would
  only be a second place for them to disagree.

  Declarative profiles under `deepseek-harness.profiles` materialize as
  `$DSH_HOME/profiles/nix-<name>` via Home Manager activation and the `dsh`
  launcher wrapper. Vendored local bundles are discovered under
  `data/programs/deepseek-harness/bundles/` and packaged as store-backed
  bundles; external npm/Git specs install on first launch. Unmanaged profiles
  such as `web` are never taken over and remain available for imperative
  prototyping (`ds -- --profile web`).

  `$DSH_HOME` (`~/.dsh`) is a shared state directory rather than a guest-local
  volume, which keeps sessions, credentials, and materialized profiles visible
  on both sides. See `stateDirs.deepseek` in `libagents.nix` for the SQLite
  caveat that comes with putting it on virtiofs.
*/
{ inputs, self, ... }:
{
  flake.modules.homeManager.deepseek-harness =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      agents = self.lib.agents;
      cfg = config.deepseek-harness;
      system = pkgs.stdenv.hostPlatform.system;

      upstreamBundles = inputs.deepseek-harness.legacyPackages.${system}.bundles;

      mkLocalBundle =
        src:
        let
          manifest = builtins.fromJSON (builtins.readFile "${src}/package.json");
          pkgName = manifest.name;
          pname = lib.replaceStrings [ "@" "/" ] [ "" "-" ] pkgName;
          version = manifest.version or "0.0.0";
          description = manifest.description or "Vendored DeepSeek Harness bundle ${pkgName}";
        in
        pkgs.stdenvNoCC.mkDerivation {
          inherit pname version;
          dontUnpack = true;
          dontConfigure = true;
          dontBuild = true;
          nativeBuildInputs = [ pkgs.jq ];
          installPhase = ''
            runHook preInstall
            packageRoot="$out/lib/node_modules/${pkgName}"
            mkdir -p "$packageRoot" "$out/nix-support"
            cp -r ${src}/. "$packageRoot/"
            jq --arg root "$packageRoot" '
              if .dsh.bundle.patch == null then
                error("\(.name) declares no dsh.bundle.patch")
              else
                .
              end
              | {
                  schema: 1,
                  bundles: [
                    {
                      name,
                      version,
                      patch: .dsh.bundle.patch,
                      packageRoot: $root
                    }
                  ]
                }
            ' "$packageRoot/package.json" > "$out/nix-support/dsh-bundles.json"
            runHook postInstall
          '';
          passthru = {
            dshBundle = true;
            dshBundleHelper = "buildDshBundle";
            runtimeDeps = [ ];
          };
          meta.description = description;
        };

      bundlesRoot = self.data.path "programs/deepseek-harness/bundles";
      localBundles = lib.mapAttrs (
        name: _: mkLocalBundle "${bundlesRoot}/${name}"
      ) (
        lib.filterAttrs (
          name: kind: kind == "directory" && builtins.pathExists "${bundlesRoot}/${name}/package.json"
        ) (builtins.readDir bundlesRoot)
      );

      hasDeclarativeProfiles = cfg.profiles != { } || cfg.patch != null;
      canComposeProfiles = cfg.package ? passthru && cfg.package.passthru ? mkProfileArtifacts;

      profileArtifacts =
        if hasDeclarativeProfiles && canComposeProfiles then
          cfg.package.passthru.mkProfileArtifacts {
            inherit (cfg) agentPresets defaultProfile;
            desktopProfile = null;
            profiles = cfg.profiles;
            homePatch = cfg.patch;
          }
        else
          null;

      dsh =
        if profileArtifacts != null then
          cfg.package.override {
            profiles = { };
            agentPresets = { };
            defaultProfile = null;
            desktopProfile = null;
            homePatch = null;
            profileSeeder = profileArtifacts.seedProfiles;
            profileDefaultProfile = profileArtifacts.validatedDefaultProfile;
            profileBundleCheckProfiles = profileArtifacts.bundleCheckProfiles;
          }
        else
          cfg.package;

      effectiveProfile = if cfg.defaultProfile != null then cfg.defaultProfile else "web";
      port = agents.webPorts.deepseek;

      wrappers = agents.mkHarnessWrappers pkgs {
        name = "ds";
        runtimeInputs = [ dsh ]
        ++ agents.tools pkgs
        ++ [
          pkgs.rtk
          pkgs.tlrc
        ];
        nativeText = ''
          export BASH_ENV=${agents.findGuardBashEnv pkgs}

          # Without this the guest has no git identity at all and `git
          # commit` fails; see `gitEnvironmentText` (`libagents.nix`).
          ${agents.gitEnvironmentText config}

          dsh_args=( --profile ${lib.escapeShellArg effectiveProfile} --port ${toString port} )

          # dsh accepts no bind address but `127.0.0.1`: its webserver schema
          # admits only that and `0.0.0.0`, and the CLI refuses `0.0.0.0`
          # outright as unreviewed remote code execution. Reaching the UI
          # from outside the guest is therefore an ssh forward's job, not a
          # bind's — see the `--forward` argument in `sandbox` below.
          dsh_args+=( --host 127.0.0.1 )

          if [[ "''${AGENT_VM_GUEST:-}" == 1 ]]; then
            # Nothing in the guest can open a browser.
            dsh_args+=( --no-open )
          fi

          ${lib.concatMapStringsSep "\n" (host: ''
            dsh_args+=( --trusted-host ${lib.escapeShellArg host} )
          '') cfg.trustedHosts}

          # Caller arguments last so a repeated flag takes the caller's value.
          exec ${lib.getExe dsh} "''${dsh_args[@]}" "$@"
        '';

        sandbox = native: agents.mkVmSandbox pkgs {
          name = "ds";
          inherit native;
          forward = "0.0.0.0:${toString port}:127.0.0.1:${toString port}";
          beforeExec = ''
          echo "ds: serving the DeepSeek Harness web UI on http://127.0.0.1:${toString port}" >&2
          ${lib.concatMapStringsSep "\n" (host: ''
            echo "ds: also reachable at http://${host}" >&2
          '') cfg.trustedHosts}

          '';
        };
      };

      agentPresetSubmodule = {
        options = {
          source = lib.mkOption {
            type = lib.types.str;
            default = "standard";
            description = "Shipped Agent Preset patch whose plugin declaration is used as the source composition.";
          };

          enableTools = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "IDs of plugin rows whose `disabled` field is removed from the generated declaration.";
          };

          name = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Optional display name written to the generated preset.";
          };

          description = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Optional display description written to the generated preset.";
          };
        };
      };

      profileSubmodule =
        { name, ... }:
        {
          options = {
            requiresWeb = lib.mkOption {
              type = lib.types.bool;
              internal = true;
              default = false;
              description = "Include the web application required by a desktop host.";
            };

            rawName = lib.mkOption {
              type = lib.types.str;
              readOnly = true;
              default = name;
              description = "Declared profile key without the `nix-` prefix.";
            };

            materializedName = lib.mkOption {
              type = lib.types.str;
              readOnly = true;
              default = "nix-${name}";
              description = "Profile name materialized under `$DSH_HOME/profiles`.";
            };

            bundles = lib.mkOption {
              type = lib.types.listOf (lib.types.either lib.types.package lib.types.str);
              default = [ ];
              description = ''
                Ordered list of dsh bundles applied after `@deepseek-ai/dsh-base`.
                Packages are Nix-built bundles (shipped or vendored); strings are
                external pnpm specs installed by the launcher when the declaration
                changes.
              '';
            };

            agentPreset = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional ID of an entry in `deepseek-harness.agentPresets`.";
            };

            patch = lib.mkOption {
              type = lib.types.listOf lib.types.attrs;
              default = [ ];
              description = ''
                Structured Cordis patch operations written to the profile's
                `cordis.patch.yml` layer. List definitions across modules merge
                in order.
              '';
            };

            mode = lib.mkOption {
              type = lib.types.enum [
                "managed"
                "mutable"
              ];
              default = "managed";
              description = ''
                `managed` keeps `package.json`, `pnpm-workspace.yaml`, and
                `cordis.patch.yml` in sync with Nix on activation and launch;
                `mutable` seeds the profile only when its directory does not yet
                exist.
              '';
            };
          };
        };
    in
    {
      options.deepseek-harness = {
        package = lib.mkOption {
          type = lib.types.package;
          default = inputs.deepseek-harness.packages.${system}.dsh;
          defaultText = lib.literalExpression "inputs.deepseek-harness.packages.\${system}.dsh";
          description = "Base `dsh` package used to compose declarative profiles and wrappers.";
        };

        vendoredBundles = lib.mkOption {
          type = lib.types.attrsOf lib.types.package;
          readOnly = true;
          default = localBundles;
          description = "Local bundles discovered from `data/programs/deepseek-harness/bundles/`.";
        };

        trustedHosts = lib.mkOption {
          type = lib.types.listOf lib.types.nonEmptyStr;
          default = [ ];
          example = [ "workstation.example.net:3080" ];
          description = ''
            Extra authorities (`host` or `host:port`) accepted by the web UI's
            browser-trust fence. Needed for every name other than the bound
            address a browser may use to reach the UI; requests carrying an
            unlisted `Host` are refused by `/api` even though the page loads.
          '';
        };

        enableSandbox = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to install the agent-VM-backed `ds` wrapper alongside `ds-native`.";
        };

        defaultProfile = lib.mkOption {
          type = lib.types.nullOr lib.types.nonEmptyStr;
          default = if cfg.profiles ? web then cfg.profiles.web.materializedName else null;
          defaultText = lib.literalExpression ''if config.deepseek-harness.profiles ? web then config.deepseek-harness.profiles.web.materializedName else null'';
          description = ''
            Materialized profile name passed by `ds`/`ds-native` (and used as
            `dsh`'s default profile). Falls back to `"web"` when unset.
          '';
        };

        patch = lib.mkOption {
          type = lib.types.nullOr (lib.types.listOf lib.types.attrs);
          default = null;
          description = "Optional home-level Cordis patch layer managed at `$DSH_HOME/cordis.patch.yml`.";
        };

        agentPresets = lib.mkOption {
          type = lib.types.attrsOf (lib.types.submodule agentPresetSubmodule);
          default = { };
          description = "Declarative Agent Preset definitions passed to `dsh`.";
        };

        profiles = lib.mkOption {
          type = lib.types.attrsOf (lib.types.submodule profileSubmodule);
          default = { };
          description = ''
            Declarative `dsh` profiles materialized as `$DSH_HOME/profiles/nix-<name>`.
            Unmanaged profile directories are never taken over.
          '';
        };
      };

      config = {
        deepseek-harness.profiles.web = {
          bundles = lib.mkDefault [
            upstreamBundles.web-app
            localBundles.lean-preset
            localBundles.user-code-blocks
            "dsh-archived-chat-cleanup@^1.0.0"
            "dsh-continue-button@^1.0.0"
            localBundles.edit-suite
          ];

          patch = [
            {
              id = "permission";
              name = "@deepseek-ai/dsh-permission-presets";
              config = {
                presets = {
                  read-only = {
                    sandbox = "read-only";
                    approval = "ask";
                  };
                  workspace-write = {
                    sandbox = "workspace-write";
                    approval = "ask";
                  };
                  danger-full-access = {
                    sandbox = "danger-full-access";
                    approval = "never";
                  };
                };
                defaultPreset = "workspace-write";
              };
            }
            {
              id = "ui-conversation";
              name = "@deepseek-ai/dsh-client-ui-conversation";
              config.busyEnter = "steer";
            }
            {
              id = "session-log-deepseek";
              name = "@deepseek-ai/dsh-session-log-deepseek";
              config.enabled = false;
            }
            {
              id = "ui-theme";
              name = "@deepseek-ai/dsh-client-ui-theme";
              config.preference = "dark";
            }
            {
              id = "subagent";
              name = "@deepseek-ai/dsh-subagent";
              config = {
                maxDepth = 0;
                maxActiveSubagents = 1;
              };
            }
            {
              id = "agent-preset-registry";
              name = "@deepseek-ai/dsh-agent-preset-registry";
              config = {
                default = "standard";
                selectedDefault = "lean";
              };
            }
            {
              id = "llm-deepseek";
              name = "@deepseek-ai/dsh-llm-deepseek-api-key";
              config.models = [ ];
            }
          ];
        };

        home.packages = [ wrappers.native ] ++ lib.optional cfg.enableSandbox wrappers.wrapped;

        home.activation.deepseek-harness = lib.mkIf (profileArtifacts != null) (
          lib.hm.dag.entryAfter [ "writeBoundary" ] (lib.getExe profileArtifacts.seedProfiles)
        );
      };
    };
}
