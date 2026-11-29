/**
  Reusable local content root for a static website.
*/
{
  flake.modules.nixos.serve-static-site-0x04 =
    { lib, ... }:
    {
      options.serve.static-site-0x04 = {
        enable = lib.mkEnableOption "the local static-site content root for 0x04.cc";

        root = lib.mkOption {
          type = lib.types.str;
          default = "/srv/www/0x04";
          description = "Root directory of the static website.";
        };
      };
    };
}
