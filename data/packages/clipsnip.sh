if (( $# != 3 )); then
  echo "Usage: clipsnip <file-or-url> <start-end> <name-without-extension>" >&2
  echo "Example: clipsnip 'recording.mkv' '1:16-1:33.5' clip" >&2
  exit 2
fi

source=$1
range=$2
output="$3.mp4"
if [[ -e $output || -L $output ]]; then
  echo "Output already exists: $output" >&2
  exit 1
fi
temp=$(mktemp -d -- "$(dirname -- "$output")/.clipsnip.XXXXXXXX")
trap 'rm -rf -- "$temp"' EXIT

# Seek directly in local files. The downloader already trims remote sources.
seek=()
if [[ -f $source ]]; then
  source=$(realpath -- "$source")
  timing=$(awk -F- '
    function seconds(t, parts, n, i, s) {
      if (t !~ /^([0-9]+:){0,2}[0-9]+([.][0-9]+)?$/) exit 1
      n = split(t, parts, ":")
      for (i = 1; i <= n; i++) s = 60 * s + parts[i]
      return s
    }
    NF == 2 {
      start = seconds($1)
      end = seconds($2)
      if (end > start) { printf "%.6f %.6f\n", start, end - start; exit }
    }
    { exit 1 }
  ' <<< "$range") || { echo "Invalid time range: $range" >&2; exit 2; }
  read -r start duration <<< "$timing"
  seek=(-ss "$start" -t "$duration")
elif [[ $source == *://* ]]; then
  yt-dlp --no-playlist --download-sections "*$range" \
    --force-keyframes --merge-output-format mp4 --remux-video mp4 \
    -o "$temp/source.%(ext)s" -- "$source"
  source="$temp/source.mp4"
  duration=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$source")
else
  echo "File not found: $source" >&2
  exit 1
fi

# Target 9 MB including audio, leaving room for muxing and encoder overshoot.
bitrate=$(awk -v duration="$duration" 'BEGIN {
  if (duration <= 0) exit 1
  rate = int(72000000 / duration - 96000)
  if (rate < 10000) exit 1
  print (rate > 5000000 ? 5000000 : rate)
}') || { echo "Clip is too long or has an invalid duration" >&2; exit 1; }

scale="scale=w='trunc(iw*min(1,720/ih)/2)*2':h='trunc(ih*min(1,720/ih)/2)*2'"
encode() {
  local -a common=(-nostdin -v error "${seek[@]}" -i "$source" -map 0:V:0
    -vf "$scale" -pix_fmt yuv420p -c:v libx264 -preset "$1" -b:v "$2"
    -passlogfile "$temp/pass")
  ffmpeg "${common[@]}" -pass 1 -an -f null /dev/null &&
    ffmpeg "${common[@]}" -pass 2 -map '0:a:0?' -c:a aac -b:a 96k \
      -movflags +faststart -y "$temp/result.mp4"
}

for preset in medium slow; do
  if encode "$preset" "$bitrate"; then
    size=$(stat -c %s "$temp/result.mp4")
    if (( size < 10000000 )); then
      ln -T -- "$temp/result.mp4" "$output"
      echo "Saved $output ($size bytes)"
      exit 0
    fi
    echo "Encoded clip is $size bytes; must be under 10 MB." >&2
  fi
  if [[ $preset == medium ]]; then
    echo "Retrying with slower compression and a lower video bitrate." >&2
    bitrate=$((bitrate * 3 / 4))
  fi
done
echo "Compression failed after two attempts; no output was saved." >&2
exit 1
