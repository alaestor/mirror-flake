{ ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      packages.mpv-cycleCommands = pkgs.stdenvNoCC.mkDerivation rec {
        pname = "mpv-cycleCommands";
        version = "0-unstable-2026-12-12";

        src = pkgs.fetchFromGitHub {
          owner = "CogentRedTester";
          repo = "mpv-scripts";
          rev = "5979cf405bcf8151bfabad28aa59c556ed603c80";
          hash = "sha256-uH4IiO44a9wAInZ3YD9acZt/Mq0iHDd1iybVBR6YBk4=";
          sparseCheckout = [ "cycle-commands.lua" ];
        };

        dontBuild = true;
        dontUnpack = true;

        installPhase = "install -Dm444 ${src}/cycle-commands.lua $out/share/mpv/scripts/cycle-commands.lua";

        passthru = {
          updatePackage = true;
          scriptName = "cycle-commands.lua";
        };

        meta = with pkgs.lib; {
          description = "Cycles through a series of commands on a keypress. Each iteration of the cycle can contain as many commands as one wants. Syntax details are at the top of the file.";
          homepage = "https://github.com/CogentRedTester/mpv-scripts";
          license = licenses.mit;
          platforms = platforms.all;
        };
      };
    };
}
