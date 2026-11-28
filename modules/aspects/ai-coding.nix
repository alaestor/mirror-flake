/**
  Bundles the Claude Code, Codex, Antigravity CLI, and DeepSeek Harness
  modules for a user environment.
*/
{ inputs, ... }:
{
  flake.modules.homeManager.ai-coding =
    { lib, pkgs, ... }:
    {
      imports = with inputs.self.modules.homeManager; [
        claude-code
        codex
        antigravity-cli
        deepseek-harness
      ];

      home.packages = [
        pkgs.herdr
      ];
    };
}
