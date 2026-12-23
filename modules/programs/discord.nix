/** Official Discord client alongside the configured Vesktop wrapper. */
{ self, ... }:
{
  flake.modules.homeManager.discord =
    { pkgs, ... }:
    {
      home.packages = [
        pkgs.discord
        (self.wrappers.vesktop.wrap { inherit pkgs; })
      ];
    };
}
