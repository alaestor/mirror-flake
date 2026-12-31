{ ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      packages.ghostty-shaders = pkgs.stdenvNoCC.mkDerivation rec {
        pname = "ghostty-shaders";
        passthru.updatePackage = true;
        version = "0-unstable-2026-11-03";

        src = pkgs.fetchFromGitHub {
          owner = "0xhckr";
          repo = "ghostty-shaders";
          rev = "6b3e4d1c88e62989e5fa626a9fa59b4a8664ce6f";
          hash = "sha256-mvx3TYvXNbJZm55GetyQL7f3497UuPx4PAAO1oaXR70=";
          sparseCheckout = [ "*.glsl" ];
        };

        dontBuild = true;
        dontUnpack = true;

        installPhase = "cp -r ${src} $out";

        meta = with pkgs.lib; {
          description = "A repository containing many free shaders to use with the ghostty terminal.";
          homepage = "https://github.com/0xhckr/ghostty-shaders";
          platforms = platforms.all;
        };
      };
    };
}
