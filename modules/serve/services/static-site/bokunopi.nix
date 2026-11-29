/**
  Reusable local content root for a static website.
*/
{
  flake.modules.nixos.serve-static-site-bokunopi =
    { lib, ... }:
    {
      options.serve.static-site-bokunopi = {
        enable = lib.mkEnableOption "the local static-site content root for bokunopi";

        root = lib.mkOption {
          type = lib.types.str;
          default = "/srv/www/bokunopi";
          description = "Root directory of the static website.";
        };
      };
    };
}
