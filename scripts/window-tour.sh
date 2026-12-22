#!/bin/zsh
# Real pictures of Perch's main views, title bar and glass included, without taking over the screen.
#
#   scripts/window-tour.sh <test notebook copy> <out folder> [Perch.app]
#
# The Debug app makes its own window far off screen (see NavStress) and walks it through Today, a task's
# panel, Notes, a note in the reader and the editor, its title in focus, a board, a new note and Settings.
# At each stop it writes "<window number> <name>" to <out>/ready.txt; this script takes the picture with
# `screencapture -l` and answers with <out>/ack-<name>. Use a copy of a notebook: nothing syncs, but the
# tour makes a new note in it.
set -eu
VAULT=$1; OUT=$2
APP=${3:-"$(cd "$(dirname "$0")/.." && pwd)/.build/debug/Build/Products/Debug/Perch.app"}
rm -rf "$OUT"; mkdir -p "$OUT"
open -n -g -a "$APP" --args -perchNavStress "$VAULT" "$OUT/result.json" -perchNavStressTour "$OUT"
last=""
for i in $(seq 1 600); do
  s=$(cat "$OUT/ready.txt" 2>/dev/null || true)
  [[ "$s" == "done" ]] && break
  if [[ -n "$s" && "$s" != "$last" ]]; then
    screencapture -x -o -l "${s%% *}" "$OUT/${s#* }.png"
    touch "$OUT/ack-${s#* }"
    last="$s"
  fi
  sleep 0.3
done
rm -f "$OUT"/ack-* "$OUT/ready.txt"
ls "$OUT"
