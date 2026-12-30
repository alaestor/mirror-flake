/**
  Codex CLI with shared agent tools, prompts, and model selectors.
*/
{ self, ... }:
{
  flake.modules.homeManager.codex =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      agents = self.lib.agents;
      cfg = config.codex;
      codexPackage = config.programs.codex.package;

      instructionFiles = {
        small = self.data.path "programs/codex/codex-instructions-small.md";
      };

      # Codex cannot unset a config.toml path with -c. Keep the default on
      # each command line so cx full can invoke the package without it.
      directCodex =
        let
          setting = "model_instructions_file=${builtins.toJSON (toString cfg.modelInstructionsFile)}";
        in
        lib.hiPrio (pkgs.writeShellScriptBin "codex" ''
          exec ${lib.getExe codexPackage} -c ${lib.escapeShellArg setting} "$@"
        '');

      cliBase = with pkgs; [
        rtk
        tlrc
      ];

      cliTools = agents.tools pkgs;

      subagents = import (self.data.path "programs/codex/agents.nix") {
        profiles = import (self.data.path "agents/subagent-profiles.nix");
      };
      toolPreamble = agents.fragments.shell pkgs + "\n" + agents.fragments.rtk + "\n" + agents.fragments.memory;
      preprompt = toolPreamble + "\n\n# Subagent policy\n" + subagents.orchestration;
      roleFiles = lib.mapAttrs (name: role:
        (pkgs.formats.toml { }).generate "codex-agent-${name}.toml" {
          inherit (role) model model_reasoning_effort;
          developer_instructions = toolPreamble + "\n\n" + role.developer_instructions;
        }
      ) subagents.roles;

      promptLayers = {
        common = {
          preamble.add = [ preprompt ];
          context.replace = [ agents.context ];
        };
      };
      mkResolvedPrompt =
        variant:
        agents.mkPrompt {
          model = "default";
          inherit variant;
          layers = promptLayers;
        };
      resolvedPrompts = {
        plain = mkResolvedPrompt "plain";
      };
      baseOverrides = [
        "developer_instructions=${builtins.toJSON resolvedPrompts.plain.preamble}"
      ];
      mkOverrideArgs =
        values:
        lib.concatMapStringsSep "\n" (value: ''
          # shellcheck disable=SC2016 # Config values are intentionally literal.
          codex_args+=( -c ${lib.escapeShellArg value} )
        '') values;

      # Case arms handed to `agents.mkSelectorLoop`; `--cx-help`/`--`/catch-all
      # are the loop's own job, not the harness's — see selector-loop.nix.
      # A selector overrides the model via --model; with no selector the wrapper
      # passes none and Codex falls back to the default stored in the config file
      # (data/programs/codex/config.toml, `model = ...`), not set here.
      codexCaseArms = ''
        luna) model="gpt-6-luna" ;;
        terra) model="gpt-6.1-terra" ;;
        sol) model="gpt-6.2-sol" ;;
        astra) model="gpt-6.3-astra" ;;
        lo|low) effort="low" ;;
        med|medium) effort="medium" ;;
        hi|high) effort="high" ;;
        xhi|xhigh) effort="xhigh" ;;
        full) instruction_file="" ;;
        small) instruction_file=${lib.escapeShellArg (toString instructionFiles.small)} ;;
        user) reviewer="user"; approval_policy="untrusted"; sandbox_mode="workspace-write" ;;
        auto) reviewer="auto_review" ;;
        bypass|yolo) approval_policy="never"; sandbox_mode="danger-full-access" ;;
      '';

      mkCodexWrapper =
        name:
        agents.mkHarnessWrappers pkgs {
          inherit name;
          runtimeInputs = cliBase ++ cliTools;
          nativeText = ''
            # The NixOS-managed hook is stable. Resolve its implementation
            # from this Home Manager generation in both native and VM sessions.
            export AGENT_DIRECTIVES_BIN=${lib.getExe (agents.directives pkgs)}

            # Harmless if Codex never exports its own `find` shell function
            # the way Claude does — the guard then just wraps plain
            # findutils. See `findGuardBashEnv`'s doc comment (`libagents.nix`).
            export BASH_ENV=${agents.findGuardBashEnv pkgs}

            # Without this the guest has no git identity at all and `git
            # commit` fails; see `gitEnvironmentText` (`libagents.nix`).
            ${agents.gitEnvironmentText config}

            # The sandbox keeps Codex's SQLite state on a persistent local
            # volume. Recreate only the Home Manager-owned links there.
            if [[ "''${AGENT_VM_GUEST:-}" == 1 ]]; then
              ${pkgs.coreutils}/bin/mkdir -p "$HOME/.codex/rules" "$HOME/.codex/skills"
              ${pkgs.coreutils}/bin/ln -sfn ${lib.escapeShellArg codexConfigFile} "$HOME/.codex/config.toml"
              ${pkgs.coreutils}/bin/ln -sfn ${lib.escapeShellArg codexContextFile} "$HOME/.codex/AGENTS.md"
              ${pkgs.coreutils}/bin/ln -sfn ${lib.escapeShellArg (self.data.path "programs/codex/default.rules")} "$HOME/.codex/rules/default.rules"
              # The guest volume persists across generations. Only links to
              # the flake's packaged skill tree are managed by this wrapper.
              managed_skill_link() {
                local target
                [[ -L "$1" ]] || return 1
                target="$(${pkgs.coreutils}/bin/readlink -- "$1")" || return 1
                [[ "$target" == /nix/store/*/data/agents/skills/* ]]
              }
              for skill_link in "$HOME/.codex/skills/"*; do
                case "''${skill_link##*/}" in
                  ${lib.concatMapStringsSep "|" lib.escapeShellArg (builtins.attrNames agents.skills)}) continue ;;
                esac
                if managed_skill_link "$skill_link"; then
                  ${pkgs.coreutils}/bin/rm -f -- "$skill_link"
                fi
              done
              ${lib.concatMapAttrsStringSep "\n" (skillName: skillPath: ''
                skill_link="$HOME/.codex/skills/"${lib.escapeShellArg skillName}
                if managed_skill_link "$skill_link"; then
                  ${pkgs.coreutils}/bin/ln -sfnT -- ${lib.escapeShellArg skillPath} "$skill_link"
                elif [[ ! -e "$skill_link" && ! -L "$skill_link" ]]; then
                  ${pkgs.coreutils}/bin/ln -sT -- ${lib.escapeShellArg skillPath} "$skill_link"
                fi
              '') agents.skills}
            fi

            model=""
            effort=""
            instruction_file=${
              lib.escapeShellArg (
                if cfg.modelInstructionsFile == null then "" else toString cfg.modelInstructionsFile
              )
            }
            reviewer="auto_review"
            approval_policy="never"
            sandbox_mode="danger-full-access"
            passthrough=()

            ${agents.mkSelectorLoop {
              caseArms = codexCaseArms;
              helpFlag = "--cx-help";
              helpLines = [
                "usage: ${name} [luna|terra|sol|astra] [lo|med|hi|xhi] [full|small] [user|auto|bypass] [--] [codex arguments...]"
              ];
              argsVar = "passthrough";
            }}

            codex_args=()
            ${mkOverrideArgs baseOverrides}
            project_memories="$(${lib.getExe (agents.memory pkgs)} session)"
            session_instructions=${lib.escapeShellArg resolvedPrompts.plain.preamble}
            [[ -z "$project_memories" ]] || session_instructions+=$'\n\n# Memory discovery\n'"$project_memories"
            codex_args+=( -c "developer_instructions=$(jq -Rn --arg text "$session_instructions" '$text')" )

            if [[ -n "$model" ]]; then
              codex_args+=( --model "$model" )
            fi
            if [[ -n "$effort" ]]; then
              codex_args+=( -c "model_reasoning_effort=\"''${effort}\"" )
            fi
            if [[ -n "$instruction_file" ]]; then
              codex_args+=( -c "model_instructions_file=\"''${instruction_file}\"" )
            fi
            if [[ -n "$reviewer" ]]; then
              codex_args+=( -c "approvals_reviewer=\"''${reviewer}\"" )
            fi
            if [[ -n "$approval_policy" ]]; then
              codex_args+=( -c "approval_policy=\"''${approval_policy}\"" )
            fi
            if [[ -n "$sandbox_mode" ]]; then
              codex_args+=( -c "sandbox_mode=\"''${sandbox_mode}\"" )
            fi

            # automatically trust the working-directory
            codex_args+=( -c "projects={\"$PWD\"={trust_level=\"trusted\"}}")

            exec ${lib.getExe codexPackage} "''${codex_args[@]}" "''${passthrough[@]}"
          '';

          sandbox =
            native:
            agents.mkVmSandbox pkgs {
              inherit (config.agents) projectMounts;
              inherit name native;
              helpFlag = "--cx-help";
              herdrAgent = "codex";
            };
        };

      normalizeSettingsValue =
        value:
        if builtins.isString value then
          builtins.replaceStrings [ "/home/user" ] [ config.home.homeDirectory ] value
        else if builtins.isList value then
          map normalizeSettingsValue value
        else if builtins.isAttrs value then
          lib.mapAttrs' (
            name: nestedValue:
            lib.nameValuePair (builtins.replaceStrings [ "/home/user" ] [ config.home.homeDirectory ] name) (
              normalizeSettingsValue nestedValue
            )
          ) value
        else
          value;
      referenceSettings = builtins.removeAttrs (normalizeSettingsValue (
        builtins.fromTOML (self.data.read "programs/codex/config.toml")
      )) [ "model_instructions_file" ];
      defaultSettings = lib.mapAttrsRecursive (_: lib.mkDefault) referenceSettings;
      codexConfigFile = (pkgs.formats.toml { }).generate "codex-config" config.programs.codex.settings;
      codexContextFile = pkgs.writeText "codex-AGENTS.md" config.programs.codex.context;
    in
    {
      imports = [
        self.modules.homeManager.agents-workspace
        self.modules.homeManager.agents-prompt-preview
      ];

      # Calling `codex features list` shows current feature flags.
      # Feature defaults: https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/features/src/lib.rs
      # Configuration types: https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/config/src/config_toml.rs
      options.codex.modelInstructionsFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = instructionFiles.small;
        defaultText = lib.literalExpression "the bundled small instruction file";
        description = "Default model instruction file used by Codex and cx; null leaves it unset.";
      };

      options.codex.patchedStatusLine = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Show live context tokens against the configured compaction budget and hide routine footer hints. Disable to restore the upstream Codex package.";
      };

      options.ai-coding.harnesses.codex.enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable the Codex harness and its wrappers.";
      };

      config = lib.mkIf config.ai-coding.harnesses.codex.enable {
        home.packages =
          let
            cxWrappers = mkCodexWrapper "cx";
          in
          [
            cxWrappers.native
            cxWrappers.wrapped
            (agents.directives pkgs)
          ] ++ lib.optional (config.programs.codex.enable && cfg.modelInstructionsFile != null) directCodex;
        agents.promptPreview.codex = resolvedPrompts;

        programs.codex = {
          enable = lib.mkDefault true;
          package = lib.mkDefault (
            if cfg.patchedStatusLine then
              pkgs.codex.overrideAttrs (old: {
                patches = (old.patches or [ ]) ++ [
                  (pkgs.writeText "codex-context-budget.patch" (
                    self.data.read "programs/codex/patches/context-budget.patch"
                  ))
                ];
              })
            else
              pkgs.codex
          );
          context = resolvedPrompts.plain.context;
          skills = agents.skills;
          rules.default = self.data.path "programs/codex/default.rules";
          settings = lib.mkMerge [
            defaultSettings
            {
              agents = lib.mapAttrs (name: role: {
                description = lib.mkDefault role.description;
                config_file = lib.mkDefault (toString roleFiles.${name});
              }) subagents.roles;
            }
          ];
        };
      };
    };
}
