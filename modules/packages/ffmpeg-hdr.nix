/**
  FFmpeg with the HDR-focused SVT-AV1 encoder and JPEG XL support.
*/
{
  perSystem = { pkgs, ... }: {
    packages.ffmpeg-hdr =
      (pkgs.ffmpeg-headless.override {
        withUnfree = false;
        withSmallBuild = false;
        withDebug = false;
        withSrt = false;
        withSsh = false;
        withRist = false;
        withQrencode = false;
        withQuirc = false;
        withAom = false;
        withDav1d = false;
        withRav1e = false;
        withJxl = true;
        withSvtav1 = true;
        svt-av1 = pkgs.svt-av1-hdr;
      }).overrideAttrs
        (_: {
          pname = "ffmpeg-hdr";
        });
  };
}
