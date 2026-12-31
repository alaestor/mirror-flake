/**
  Command-line video encoding and clipping with HDR-capable FFmpeg.
*/
{ self, ... }:
{
  flake.modules.homeManager.encode =
    { pkgs, ... }:
    let
      inherit (self.packages.${pkgs.stdenv.hostPlatform.system}) ffmpeg-hdr clipsnip;
    in
    {
      home.packages = [
        ffmpeg-hdr
        clipsnip
      ];
    };
}
