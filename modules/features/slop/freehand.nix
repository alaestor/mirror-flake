/**
  Freehand runs in the shared guest as `fh` or directly on the host as
  `fh-native`. Both pass arguments through to the upstream CLI.
*/
{ inputs, self, ... }:
{
  flake.modules.homeManager.freehand =
    { config, lib, pkgs, ... }:
    let
      agents = self.lib.agents;
      cfg = config.freehand;
      wrappers = agents.mkHarnessWrappers pkgs {
        name = "fh";
        runtimeInputs = [ cfg.package ] ++ agents.tools pkgs;
        nativeText = ''
          export BASH_ENV=${agents.findGuardBashEnv pkgs}
          ${agents.gitEnvironmentText config}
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
          default = inputs.alpkgs.packages.${pkgs.stdenv.hostPlatform.system}.freehand;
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

      config.home.packages = lib.mkIf config.ai-coding.harnesses.freehand.enable (
        [ wrappers.native ] ++ lib.optional cfg.enableSandbox wrappers.wrapped
      );
    };
}
