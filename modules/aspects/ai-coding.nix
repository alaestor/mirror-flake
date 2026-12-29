/**
  Bundles coding harnesses for a user environment and selects their guest state.
*/
{ self, ... }:
let
  hm = self.modules.homeManager;
  bundle = {
    claude = hm.claude-code;
    codex = hm.codex;
    antigravity = hm.antigravity-cli;
    deepseek = hm.deepseek-harness;
    freehand = hm.freehand;
  };
in
{
  # Directive logs are shared infrastructure, not a harness.
  flake.lib.agents.codingVmContributionsFor = home:
    self.lib.agents.vmContributionsFor home ([ "directives" ] ++ builtins.attrNames bundle);

  flake.modules.homeManager.ai-coding =
    { pkgs, ... }:
    {
      imports = builtins.attrValues bundle;
      home.packages = [ pkgs.herdr ];
    };
}
