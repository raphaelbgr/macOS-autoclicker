#!/usr/bin/env bash
# check-screenshots.sh <dir>
# SHOTS_OK count=<n>   iff the dir holds 1-10 PNGs, all the same size, that size is one of the
#                      Mac App Store sizes (2880x1800, 2560x1600, 1440x900, 1280x800), no alpha.
# SHOTS_FAIL <file> <why> otherwise (exit 1).
# Rules: https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/
set -u
dir="${1:-}"
fail() { echo "SHOTS_FAIL $1 $2"; exit 1; }
[ -n "$dir" ] && [ -d "$dir" ] || fail "${dir:-<none>} not a directory"
command -v sips >/dev/null || fail sips "sips not found"

files=()
while IFS= read -r f; do files+=("$f"); done < <(find "$dir" -maxdepth 1 -type f -iname '*.png' | LC_ALL=C sort)
n=${#files[@]}
[ "$n" -ge 1 ] || fail "$dir" "no PNG files"
[ "$n" -le 10 ] || fail "$dir" "$n PNGs found, maximum is 10"

first=""
for f in "${files[@]}"; do
  b=$(basename "$f")
  info=$(sips -g format -g pixelWidth -g pixelHeight -g hasAlpha "$f" 2>/dev/null) || fail "$b" "sips could not read the file"
  fmt=$(printf '%s\n' "$info" | awk '/format:/{print $2}')
  w=$(printf '%s\n' "$info" | awk '/pixelWidth:/{print $2}')
  h=$(printf '%s\n' "$info" | awk '/pixelHeight:/{print $2}')
  a=$(printf '%s\n' "$info" | awk '/hasAlpha:/{print $2}')
  [ "$fmt" = "png" ] || fail "$b" "format is '$fmt', not png"
  case "${w}x${h}" in
    2880x1800|2560x1600|1440x900|1280x800) ;;
    *) fail "$b" "size ${w}x${h} is not 2880x1800, 2560x1600, 1440x900 or 1280x800" ;;
  esac
  [ "$a" = "no" ] || fail "$b" "has an alpha channel (hasAlpha: $a)"
  if [ -z "$first" ]; then first="${w}x${h}"; elif [ "$first" != "${w}x${h}" ]; then
    fail "$b" "size ${w}x${h} differs from the others (${first})"
  fi
done
echo "SHOTS_OK count=$n"
