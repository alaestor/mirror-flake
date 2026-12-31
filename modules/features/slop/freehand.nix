/**
  Freehand runs in the shared guest as `fh` or directly on the host as
  `fh-native`. Both expose the shared user instructions at `~/.freehand/AGENTS.md`
  and pass arguments through to the upstream CLI.
*/
{ self, ... }:
{
  flake.modules.homeManager.freehand =
    { config, lib, pkgs, ... }:
    let
      agents = self.lib.agents;
      cfg = config.freehand;
      instructions = pkgs.writeText "freehand-AGENTS.md" agents.context;
      wrappers = agents.mkHarnessWrappers pkgs {
        name = "fh";
        runtimeInputs = [ cfg.package pkgs.coreutils ] ++ agents.tools pkgs;
        nativeText = ''
          export BASH_ENV=${agents.findGuardBashEnv pkgs}
          ${agents.gitEnvironmentText config}
          # The guest has its own persistent Freehand home and no Home Manager.
          if [[ "''${AGENT_VM_GUEST:-}" == 1 && "''${FREEHAND_HOME:-$HOME/.freehand}" == "$HOME/.freehand" ]]; then
            mkdir -p "$HOME/.freehand"
            ln -sfnT ${instructions} "$HOME/.freehand/AGENTS.md"
          fi
          exec ${lib.getExe cfg.package} "$@"
        '';
        sandbox = native: agents.mkVmSandbox pkgs {
          inherit (config.agents) projectMounts;
          name = "fh";
          inherit native;
          herdrAgent = "freehand";
        };
      };
    in
    {
      imports = [ self.modules.homeManager.agents-workspace ];

      options.freehand = {
        package = lib.mkOption {
          type = lib.types.package;
          default = self.packages.${pkgs.stdenv.hostPlatform.system}.freehand;
          description = "Freehand CLI used by both wrappers.";
        };
        enableSandbox = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Whether to install the agent-VM-backed `fh` alongside `fh-native`.";
        };
      };

      options.ai-coding.harnesses.freehand.enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable the Freehand harness and its wrappers.";
      };

      config = lib.mkIf config.ai-coding.harnesses.freehand.enable {
        home.file.".freehand/AGENTS.md".source = instructions;
        home.packages = [ wrappers.native ] ++ lib.optional cfg.enableSandbox wrappers.wrapped;
      };
    };
}
