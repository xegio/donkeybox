#!/usr/bin/env bash
# Turn a practice-run recording into a short time-lapse.
#   tools/timelapse.sh run-20261210-2240.webm [SECONDS] [CUTS]     -> run-20261210-2240-timelapse.mp4
#   SECONDS  length of the result (default 90)
#   CUTS     stretches of the recording to drop first, in seconds, e.g. "0-3,812-815" (a boot logo, a pause)
set -Eeuo pipefail
in=$1 want=${2:-90} cuts=${3:-}
command -v ffmpeg >/dev/null || { echo "Needs ffmpeg (apt install ffmpeg / brew install ffmpeg)." >&2; exit 1; }
len=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$in")
drop="" cut_len=0
if [[ -n $cuts ]]; then
  IFS=, read -ra parts <<<"$cuts"
  for p in "${parts[@]}"; do
    [[ $p =~ ^([0-9.]+)-([0-9.]+)$ ]] || { echo "Bad cut '$p' (use START-END in seconds)" >&2; exit 1; }
    drop+="${drop:++}between(t,${BASH_REMATCH[1]},${BASH_REMATCH[2]})"
    cut_len=$(awk -v c="$cut_len" -v a="${BASH_REMATCH[1]}" -v b="${BASH_REMATCH[2]}" 'BEGIN { print c + b - a }')
  done
fi
speed=$(awk -v l="$len" -v c="$cut_len" -v w="$want" 'BEGIN { s = (l - c) / w; if (s < 1) s = 1; printf "%.3f", s }')
vf="setpts=PTS/${speed}"
# After dropping frames, renumber the rest at the recording's own frame rate (webm often has no fixed FRAME_RATE).
fr=$(ffprobe -v error -select_streams v:0 -show_entries stream=avg_frame_rate -of csv=p=0 "$in"); [[ $fr =~ ^[1-9] ]] || fr=15
[[ -n $drop ]] && vf="select='not(${drop})',setpts=N/(${fr})/TB,setpts=PTS/${speed}"
out=${in%.*}-timelapse.mp4
echo "$(printf '%.0f' "$len") s${cuts:+ minus cuts ${cut_len} s} -> ${want} s (${speed}x)"
ffmpeg -hide_banner -loglevel warning -stats -i "$in" -an \
  -vf "${vf},fps=30,scale=1920:-2:flags=lanczos" -c:v libx264 -preset slow -crf 20 -pix_fmt yuv420p \
  -movflags +faststart "$out"
echo "Wrote $out"
