/**
  Antigravity CLI, with explicit native and agent-VM-backed entry points.

  `ag` runs in the shared guest; `ag-native` is the explicit host bypass.
  The vendor's `agy` binary remains an implementation detail of the wrappers.
*/
{ inputs, self, ... }:
{
  flake.modules.homeManager.antigravity-cli =
    { config, lib, pkgs, ... }:
    let
      agents = self.lib.agents;
      cli = pkgs.antigravity-cli;
      directives = agents.directives pkgs;
      defaultAgentName = "lean";
      defaultTools = [
        "read_file"
        "write_file"
        "edit_file"
        "run_command"
        "manage_task"
        "search_web"
        "invoke_subagent"
        "define_subagent"
        "manage_subagents"
        "send_message"
        "ask_question"
      ];
      instructions = self.data.path "programs/antigravity/antigravity-instructions.md";
      promptLayers = {
        common = {
          system = instructions;
          preamble.add = [
            (agents.fragments.shell pkgs)
            agents.fragments.rtk
            agents.fragments.memory
          ];
          context.replace = [ agents.context ];
        };
      };
      resolvedPrompt = agents.mkPrompt {
        model = "default";
        variant = "plain";
        layers = promptLayers;
      };
      defaultAgentFile = pkgs.writeText "antigravity-${defaultAgentName}-agent.md" ''
        ---
        name: ${defaultAgentName}
        description: Primary coding agent with shared instructions and a minimal toolset.
        mainAgent: true
        subagent: false
        tools:
        ${lib.concatMapStringsSep "\n" (tool: "  - ${tool}") defaultTools}
        ---

        ${builtins.readFile resolvedPrompt.system}

        ${resolvedPrompt.preamble}

        ${resolvedPrompt.context}
      '';
      # TODO(workaround): antigravity lacks UserPromptSubmit hook; see [antigravity-cli#1829](https://github.com/google-antigravity/antigravity-cli/issues/1829)
      hooks = pkgs.writeText "antigravity-hooks.json" (builtins.toJSON {
        "agent-directives" = {
          PreInvocation = [ { command = "${lib.getExe directives} hook antigravity pre"; timeout = 120; } ];
          Stop = [ { command = "${lib.getExe directives} hook antigravity stop"; } ];
        };
      });
      statusLine = pkgs.writers.writePython3Bin "ag-statusline" {
        flakeIgnore = [ "E501" ];
      } (self.data.read "programs/antigravity/statusline.py");
      sessionSettings = pkgs.writeText "antigravity-session-settings.json" (builtins.toJSON {
        statusLine = {
          type = "command";
          command = lib.getExe statusLine;
        };
      });
      selectorArms = ''
        lo|low) effort="low" ;;
        med|medium) effort="medium" ;;
        hi|high) effort="high" ;;
        xhi|xhigh) effort="xhigh" ;;
        max) effort="max" ;;
        user|manual) skip_permissions=0; mode="" ;;
        edits|accept-edits) skip_permissions=0; mode="accept-edits" ;;
        auto) skip_permissions=0; mode="auto" ;;
        plan) skip_permissions=0; mode="plan" ;;
        bypass|yolo) skip_permissions=1; mode="" ;;
        default) agent_name="" ;;
      '';
      wrappers = agents.mkHarnessWrappers pkgs {
        name = "ag";
        runtimeInputs = [ cli pkgs.rtk pkgs.tlrc ] ++ agents.tools pkgs;
        nativeText = ''
          export BASH_ENV=${agents.findGuardBashEnv pkgs}
          export AGENT_DIRECTIVES_ANTIGRAVITY=1
          # Lower agy's auto-compaction threshold; the vendor variable takes a
          # token count, K/M shorthand, or a percentage of the context window.
          export AGY_CLI_AUTO_COMPACT_OVERRIDE=250K
          ${agents.gitEnvironmentText config}

          if [[ "''${AGENT_VM_GUEST:-}" == 1 ]]; then
            ${pkgs.coreutils}/bin/mkdir -p "$HOME/.gemini/config/skills" "$HOME/.gemini/config/agents/${defaultAgentName}"
            ${pkgs.coreutils}/bin/ln -sfn ${lib.escapeShellArg hooks} "$HOME/.gemini/config/hooks.json"
            ${pkgs.coreutils}/bin/ln -sfn ${lib.escapeShellArg defaultAgentFile} "$HOME/.gemini/config/agents/${defaultAgentName}/agent.md"
            ${lib.concatMapStringsSep "\n" (skillName: ''
              ${pkgs.coreutils}/bin/ln -sfn ${lib.escapeShellArg agents.skills.${skillName}} "$HOME/.gemini/config/skills/${skillName}"
            '') (builtins.attrNames agents.skills)}
          fi

          agent_name=${lib.escapeShellArg defaultAgentName}
          effort=""
          mode=""
          skip_permissions=1
          passthrough=()
          ${agents.mkSelectorLoop {
            caseArms = selectorArms;
            helpFlag = "--ag-help";
            helpLines = [
              "usage: ag [lo|med|hi|xhi|max] [user|edits|auto|plan|bypass] [default] [--] [agy arguments...]"
              "defaults to --agent ${defaultAgentName} and --dangerously-skip-permissions"
              "pass user/edits/auto/plan to re-enable prompts, or default/--agent default for stock agy"
              "use agy --model <name> for account-specific models"
            ];
          }}

          filtered_passthrough=()
          has_settings=0
          for (( i = 0; i < ''${#passthrough[@]}; i++ )); do
            arg="''${passthrough[i]}"
            case "$arg" in
              --agent)
                if (( i + 1 < ''${#passthrough[@]} )); then
                  next="''${passthrough[i + 1]}"
                  agent_name=""
                  if [[ "$next" != "default" ]]; then
                    filtered_passthrough+=( "$arg" "$next" )
                  fi
                  i=$((i + 1))
                  continue
                fi
                filtered_passthrough+=( "$arg" )
                ;;
              --agent=*)
                val="''${arg#--agent=}"
                agent_name=""
                if [[ "$val" != "default" ]]; then
                  filtered_passthrough+=( "$arg" )
                fi
                ;;
              --settings|--settings=*)
                has_settings=1
                filtered_passthrough+=( "$arg" )
                ;;
              --dangerously-skip-permissions)
                skip_permissions=1
                ;;
              *)
                filtered_passthrough+=( "$arg" )
                ;;
            esac
          done

          agy_args=()
          [[ -z "$agent_name" ]] || agy_args+=( --agent "$agent_name" )
          [[ "$has_settings" == 1 ]] || agy_args+=( --settings ${lib.escapeShellArg sessionSettings} )
          [[ -z "$effort" ]] || agy_args+=( --effort "$effort" )
          [[ -z "$mode" ]] || agy_args+=( --mode "$mode" )
          if [[ "$skip_permissions" != 0 ]]; then
            export AG_SKIP_PERMISSIONS=1
            agy_args+=( --dangerously-skip-permissions )
          else
            unset AG_SKIP_PERMISSIONS
          fi
          exec ${lib.getExe cli} "''${agy_args[@]}" "''${filtered_passthrough[@]}"
        '';
        sandbox = native: agents.mkVmSandbox pkgs {
          inherit (config.agents) projectMounts;
          name = "ag";
          inherit native;
          helpFlag = "--ag-help";
          herdrAgent = "agy";
        };
      };
    in
    {
      imports = [
        self.modules.homeManager.agents-workspace
        inputs.self.modules.homeManager.agents-prompt-preview
      ];

      options.antigravity-cli.enableSandbox = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to install the agent-VM-backed `ag` wrapper alongside `ag-native`.";
      };

      options.ai-coding.harnesses.antigravity.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable the Antigravity harness and its wrappers.";
      };

      config = lib.mkIf config.ai-coding.harnesses.antigravity.enable {
        home.packages = [ wrappers.native ]
          ++ lib.optional config.antigravity-cli.enableSandbox wrappers.wrapped;
        agents.promptPreview.antigravity.plain = resolvedPrompt;
        home.file = {
          ".gemini/config/hooks.json".source = hooks;
          ".gemini/config/agents/${defaultAgentName}/agent.md".source = defaultAgentFile;
        }
        // lib.mapAttrs' (
          skillName: skillPath:
          lib.nameValuePair ".gemini/config/skills/${skillName}" { source = skillPath; }
        ) agents.skills;
      };
    };
}
