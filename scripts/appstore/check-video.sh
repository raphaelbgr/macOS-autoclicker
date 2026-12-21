#!/usr/bin/env bash
# check-video.sh <dir>
# VIDEO_OK <file> <seconds>s <w>x<h>  iff the dir has an .mp4/.mov with duration >= 15 s.
# VIDEO_FAIL <why> otherwise (exit 1). Uses ffprobe (ffmpeg) for duration and size.
set -u
dir="${1:-}"
fail() { echo "VIDEO_FAIL $*"; exit 1; }
[ -n "$dir" ] && [ -d "$dir" ] || fail "${dir:-<none>} not a directory"
command -v ffprobe >/dev/null || fail "ffprobe not installed (brew install ffmpeg)"
found=0; why=""
while IFS= read -r f; do
  found=1
  out=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -show_entries format=duration \
        -of default=noprint_wrappers=1 "$f" 2>/dev/null) || { why="$(basename "$f"): ffprobe could not read it"; continue; }
  w=$(printf '%s\n' "$out" | sed -n 's/^width=//p' | head -1)
  h=$(printf '%s\n' "$out" | sed -n 's/^height=//p' | head -1)
  d=$(printf '%s\n' "$out" | sed -n 's/^duration=//p' | head -1)
  [ -n "$w" ] && [ -n "$d" ] && [ "$d" != "N/A" ] || { why="$(basename "$f"): no video stream or duration"; continue; }
  if awk -v d="$d" 'BEGIN{exit !(d>=15)}'; then
    printf 'VIDEO_OK %s %.1fs %sx%s\n' "$(basename "$f")" "$d" "$w" "$h"; exit 0
  fi
  why="$(basename "$f"): duration $(printf '%.1f' "$d")s is under 15s"
done < <(find "$dir" -maxdepth 1 -type f \( -iname '*.mp4' -o -iname '*.mov' \) | LC_ALL=C sort)
[ "$found" = 1 ] || fail "no .mp4 or .mov in $dir"
fail "$why"
