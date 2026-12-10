#!/usr/bin/env bash
# Turn a practice-run recording into a short time-lapse.
#   tools/timelapse.sh run-20261210-2240.webm [SECONDS]      (default 90 s) -> run-20261210-2240-timelapse.mp4
set -Eeuo pipefail
in=$1 want=${2:-90}
command -v ffmpeg >/dev/null || { echo "Needs ffmpeg (apt install ffmpeg / brew install ffmpeg)." >&2; exit 1; }
len=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$in")
speed=$(awk -v l="$len" -v w="$want" 'BEGIN { s = l / w; if (s < 1) s = 1; printf "%.3f", s }')
out=${in%.*}-timelapse.mp4
echo "$(printf '%.0f' "$len") s -> ${want} s (${speed}x)"
ffmpeg -hide_banner -loglevel warning -stats -i "$in" -an \
  -vf "setpts=PTS/${speed},fps=30,scale=1920:-2:flags=lanczos" -c:v libx264 -preset slow -crf 20 -pix_fmt yuv420p \
  -movflags +faststart "$out"
echo "Wrote $out"
