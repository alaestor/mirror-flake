/**
  Antigravity CLI, with explicit native and agent-VM-backed entry points.

  `ag` runs in the shared guest; `ag-native` is the explicit host bypass.
  The vendor's `agy` binary remains an implementation detail of the wrappers.
*/
{ self, ... }:
{
  flake.modules.homeManager.antigravity-cli =
    { config, lib, pkgs, ... }:
    let
      agents = self.lib.agents;
      cli = pkgs.antigravity-cli;
      directives = agents.directives pkgs;
      # TODO(workaround): antigravity lacks UserPromptSubmit hook; see https://github.com/google-antigravity/antigravity-cli/issues/1829
      hooks = pkgs.writeText "antigravity-hooks.json" (builtins.toJSON {
        "agent-directives" = {
          PreInvocation = [ { command = "${lib.getExe directives} hook antigravity pre"; timeout = 120; } ];
          Stop = [ { command = "${lib.getExe directives} hook antigravity stop"; } ];
        };
      });
      selectorArms = ''
        lo|low) effort="low" ;;
        med|medium) effort="medium" ;;
        hi|high) effort="high" ;;
        xhi|xhigh) effort="xhigh" ;;
        max) effort="max" ;;
        edits|accept-edits) mode="accept-edits" ;;
        auto) mode="auto" ;;
        plan) mode="plan" ;;
        bypass|yolo) skip_permissions=1 ;;
      '';
      wrappers = agents.mkHarnessWrappers pkgs {
        name = "ag";
        runtimeInputs = [ cli ] ++ agents.tools pkgs;
        nativeText = ''
          export BASH_ENV=${agents.findGuardBashEnv pkgs}
          export AGENT_DIRECTIVES_ANTIGRAVITY=1
          ${agents.gitEnvironmentText config}

          if [[ "''${AGENT_VM_GUEST:-}" == 1 ]]; then
            ${pkgs.coreutils}/bin/mkdir -p "$HOME/.gemini/config/skills"
            ${pkgs.coreutils}/bin/ln -sfn ${lib.escapeShellArg hooks} "$HOME/.gemini/config/hooks.json"
            ${lib.concatMapStringsSep "\n" (skillName: ''
              ${pkgs.coreutils}/bin/ln -sfn ${lib.escapeShellArg agents.skills.${skillName}} "$HOME/.gemini/config/skills/${skillName}"
            '') (builtins.attrNames agents.skills)}
          fi

          effort=""
          mode=""
          skip_permissions=0
          passthrough=()
          ${agents.mkSelectorLoop {
            caseArms = selectorArms;
            helpFlag = "--ag-help";
            helpLines = [
              "usage: ag [lo|med|hi|xhi|max] [edits|auto|plan] [bypass] [--] [agy arguments...]"
              "use agy --model <name> for account-specific models"
            ];
          }}

          agy_args=()
          [[ -z "$effort" ]] || agy_args+=( --effort "$effort" )
          [[ -z "$mode" ]] || agy_args+=( --mode "$mode" )
          [[ "$skip_permissions" == 0 ]] || agy_args+=( --dangerously-skip-permissions )
          exec ${lib.getExe cli} "''${agy_args[@]}" "''${passthrough[@]}"
        '';
        sandbox = native: agents.mkVmSandbox pkgs {
          name = "ag";
          inherit native;
          helpFlag = "--ag-help";
        };
      };
    in
    {
      options.antigravity-cli.enableSandbox = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to install the agent-VM-backed `ag` wrapper alongside `ag-native`.";
      };

      config.home.packages = [ wrappers.native ]
        ++ lib.optional config.antigravity-cli.enableSandbox wrappers.wrapped;
      config.home.file = {
        ".gemini/config/hooks.json".source = hooks;
      }
      // lib.mapAttrs' (
        skillName: skillPath:
        lib.nameValuePair ".gemini/config/skills/${skillName}" { source = skillPath; }
      ) agents.skills;
    };
}
