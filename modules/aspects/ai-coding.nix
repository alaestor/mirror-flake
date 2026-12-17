/**
  Bundles the Claude Code, Codex, Antigravity CLI, and DeepSeek Harness
  modules for a user environment.
*/
{ self, ... }:
let
  hm = self.modules.homeManager;
  bundle = {
    claude = hm.claude-code;
    codex = hm.codex;
    antigravity = hm.antigravity-cli;
    deepseek = hm.deepseek-harness;
  };
in
{
  # Directive logs are shared infrastructure, not a fifth harness.
  flake.lib.agents.codingVmContributionsFor = home:
    self.lib.agents.vmContributionsFor home ([ "directives" ] ++ builtins.attrNames bundle);

  flake.modules.homeManager.ai-coding =
    { pkgs, ... }:
    {
      imports = builtins.attrValues bundle;
      home.packages = [ pkgs.herdr ];
    };
}
