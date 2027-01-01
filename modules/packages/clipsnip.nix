{ self, ... }:
{
  perSystem =
    { pkgs, self', ... }:
    {
      /**
        Cut a local video or a yt-dlp URL into an MP4 under 10 MB.
        Example: clipsnip "recording.mkv" 1:16-1:33.5 highlight
      */
      packages.clipsnip = pkgs.writeShellApplication {
        name = "clipsnip";
        runtimeInputs = with pkgs; [
          coreutils
          gawk
          self'.packages.ffmpeg-hdr
          # Use the same FFmpeg on PATH for yt-dlp section downloads.
          (yt-dlp.override { ffmpegSupport = false; })
        ];
        text = self.data.read "packages/clipsnip.sh";
      };

      checks.pkg-clipsnip-local = pkgs.runCommand "clipsnip-local" {
        nativeBuildInputs = [
          self'.packages.clipsnip
          self'.packages.ffmpeg-hdr
        ];
      } ''
        ffmpeg -v error -f lavfi -i testsrc2=size=160x90:rate=10:duration=2 \
          -c:v libsvtav1 -preset 12 "local video.mkv"
        clipsnip "local video.mkv" 0:01-1.5 "my clip"
        test "$(ffprobe -v error -count_frames -select_streams v:0 \
          -show_entries stream=nb_read_frames -of csv=p=0 "my clip.mp4")" = 5
        test "$(stat -c %s "my clip.mp4")" -lt 10000000
        if clipsnip "local video.mkv" 0-1 "my clip"; then exit 1; fi
        if clipsnip "local video.mkv" 1-0 invalid; then exit 1; fi
        test ! -e invalid.mp4
        # Force the exact size boundary without relying on encoder overshoot.
        ffmpeg() {
          command ffmpeg "$@" || return 1
          if [[ ''${!#} == */result.mp4 ]]; then
            echo "$*" >> attempts
            if [[ $* == *"-preset medium"* || $fail_both == yes ]]; then
              truncate -s 10000000 "''${!#}"
            fi
          fi
        }
        export -f ffmpeg
        fail_both=no clipsnip "local video.mkv" 0-1 retry
        test -s retry.mp4
        test "$(wc -l < attempts)" = 2
        : > attempts
        if fail_both=yes clipsnip "local video.mkv" 0-1 rejected; then exit 1; fi
        test "$(wc -l < attempts)" = 2
        test ! -e rejected.mp4
        touch "$out"
      '';
    };
}
