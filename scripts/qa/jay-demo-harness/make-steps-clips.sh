#!/bin/bash
set -euo pipefail
out=${1:?supply the demo worktree media directory}
section3=${JAY_SECTION3_START:-53}
# The sort clips captions change at section 3s start; rebuild it when that start changes.
if [[ "$(cat "$out/w4g-jay-sort.section3" 2>/dev/null)" != "$section3" ]]; then rm -f "$out/w4g-jay-sort.mp4"; fi
temp=$(mktemp -d)
finish() {
  find "$temp" -type f -delete
  rmdir "$temp"
}
trap finish EXIT
make_clip() {
  local name=$1 duration=$2 color=$3 seconds caption
  local final="$out/w4g-jay-$name.mp4"
  if [[ -s "$final" ]]; then return; fi
  for (( seconds=0; seconds<duration; seconds++ )); do
    case "$name" in
      load) caption='Load the seedling list' ;;
      extra) caption='Sort by two fields' ;;
      sort)
        if (( seconds < 20 )); then caption='1  Start the seedling list'
        elif (( seconds < section3 )); then caption='2  Loop through the list'
        else caption='3  Sort and print the list'
        fi ;;
    esac
    magick -size 1280x720 "xc:$color" -fill white -font /System/Library/Fonts/Helvetica.ttc \
      -gravity center -pointsize 150 -annotate +0-60 "$(printf '%d:%02d' "$((seconds/60))" "$((seconds%60))")" \
      -pointsize 54 -annotate +0+120 "$caption" "$(printf '%s/f%02d.png' "$temp" "$seconds")"
  done
  ffmpeg -loglevel error -y -framerate 1 -i "$temp/f%02d.png" -t "$duration" \
    -vf fps=25,format=yuv420p -c:v libx264 -g 25 -keyint_min 25 -sc_threshold 0 -movflags +faststart -an "$temp/clip.mp4"
  mv "$temp/clip.mp4" "$final"
}
make_clip load 40 '#25433c'
make_clip sort 60 '#1f3a34'
echo "$section3" > "$out/w4g-jay-sort.section3"
make_clip extra 20 '#173e52'
# v3 (--live-cohort): three-minute class recordings with their section titles burned in.
make_class_clip() {
  local name=$1 topic=$2 color=$3 seconds caption
  local final="$out/$name.mp4"
  if [[ -s "$final" ]]; then return; fi
  for (( seconds=0; seconds<180; seconds++ )); do
    if (( seconds < 40 )); then caption='Recap'
    elif (( seconds < 130 )); then caption='Live coding'
    else caption='Q&A'
    fi
    magick -size 1280x720 "xc:$color" -fill white -font /System/Library/Fonts/Helvetica.ttc \
      -gravity north -pointsize 44 -annotate +0+70 "$topic" \
      -gravity center -pointsize 150 -annotate +0-20 "$(printf '%d:%02d' "$((seconds/60))" "$((seconds%60))")" \
      -pointsize 60 -annotate +0+150 "$caption" "$(printf '%s/c%03d.png' "$temp" "$seconds")"
  done
  ffmpeg -loglevel error -y -framerate 1 -i "$temp/c%03d.png" -t 180 \
    -vf fps=25,format=yuv420p -c:v libx264 -g 25 -keyint_min 25 -sc_threshold 0 -movflags +faststart -an "$temp/clip.mp4"
  mv "$temp/clip.mp4" "$final"
  find "$temp" -name 'c*.png' -type f -delete
}
if [[ "${JAY_LIVE_COHORT:-}" == 1 ]]; then
  make_class_clip week-1-class-variables 'Week 1 class: Variables' '#2b3f5c'
  make_class_clip week-2-class-loops 'Week 2 class: Loops' '#3a2f55'
  make_class_clip week-3-class-arrays 'Week 3 class: Arrays' '#1d4a5a'
fi
