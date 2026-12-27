/**
  OBS Studio with HDR-capable FFmpeg, PipeWire audio capture and WebRTC sender tuning.
*/
{ inputs, lib, self, ... }:
{
  flake.modules.homeManager.obs-studio =
    { pkgs, ... }:
    let
      alpkgs = inputs.alpkgs.packages.${pkgs.stdenv.hostPlatform.system};
    in
    {
      programs.obs-studio = {
        enable = lib.mkDefault true;
        package = lib.mkDefault (pkgs.obs-studio.override { ffmpeg = alpkgs.ffmpeg-hdr; });
        plugins = [ pkgs.obs-studio-plugins.obs-pipewire-audio-capture ];
      };
    };

  flake.modules.nixos.obs-studio = {
    imports = [ self.modules.nixos.webrtc-sender ];
    webrtcSender.enable = lib.mkDefault true;
    userEnvironment.sharedModules = [ self.modules.homeManager.obs-studio ];
  };
}
