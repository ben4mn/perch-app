#!/bin/sh
# Makes a new notebook from the starter template (Starter/notebook), dated today.
#
#   scripts/new-notebook.sh <new or empty folder> [--no-git]
#
# It makes a Git repository with a first commit, which sync and the Relay need. --no-git leaves that out.
# It never writes into a folder that has anything in it. Tests: python3 scripts/test_starter.py
set -eu
usage() { echo "Usage: scripts/new-notebook.sh <new or empty folder> [--no-git]" >&2; exit 2; }
stop() { echo "$1" >&2; exit 1; }

TARGET="" GIT=1
for argument in "$@"; do
  case "$argument" in
    --no-git) GIT=0 ;;
    ""|-*) usage ;;
    *) [ -z "$TARGET" ] || usage; TARGET="$argument" ;;
  esac
done
[ -n "$TARGET" ] || usage
case "$TARGET" in /*) ;; *) TARGET="$PWD/$TARGET" ;; esac
case "/$TARGET/" in */../*) stop "Give the folder without '..' in it." ;; esac

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
TEMPLATE="$REPO/Starter/notebook"
[ -f "$TEMPLATE/AGENTS.md" ] || stop "The template is missing: $TEMPLATE"

if [ -e "$TARGET" ] || [ -L "$TARGET" ]; then
  [ -d "$TARGET" ] || stop "$TARGET is not a folder. Nothing was changed."
  [ -z "$(ls -A "$TARGET")" ] || stop "$TARGET isn't empty. Give a new or empty folder. Nothing was changed."
fi
# Outside this repository, judged from the nearest folder on the way that exists already.
EXISTING="$TARGET"
while [ ! -d "$EXISTING" ]; do EXISTING="$(dirname "$EXISTING")"; done
case "$(cd "$EXISTING" && pwd -P)/" in
  "$REPO/"*) stop "Put the notebook outside Perch's own repository. Nothing was changed." ;;
esac
if [ "$GIT" -eq 1 ]; then
  command -v git >/dev/null 2>&1 || stop "Git isn't installed. Run: xcode-select --install   (or use --no-git)"
  # Asked from the folder the notebook will be in, since Git settings can depend on it.
  git -C "$EXISTING" var GIT_AUTHOR_IDENT >/dev/null 2>&1 || stop 'Git needs your name for the first commit. Run these, then try again (or use --no-git):
  git config --global user.name "Your Name"
  git config --global user.email "you@example.com"'
fi

mkdir -p "$TARGET"
TARGET="$(cd "$TARGET" && pwd -P)"
TODAY="$(date +%Y-%m-%d)"
(cd "$TEMPLATE" && find . -type f ! -name .DS_Store) | while IFS= read -r file; do
  mkdir -p "$TARGET/$(dirname "$file")"
  sed "s/2026-01-05/$TODAY/g" "$TEMPLATE/$file" > "$TARGET/$file"
done

if [ "$GIT" -eq 1 ]; then
  git -C "$TARGET" init -q -b main
  git -C "$TARGET" add -A
  git -C "$TARGET" commit -q -m "Start the notebook" || stop "The files are in $TARGET, but Git couldn't make the first commit. Fix what it says above, then run:
  git -C \"$TARGET\" commit -m \"Start the notebook\""
fi

echo "Your notebook is in $TARGET"
echo
echo "Next:"
echo "  1. Open AGENTS.md there and fill in the <angle brackets>. Every agent is given that file."
echo "  2. In Perch, choose Open a notebook folder and pick it."
if [ "$GIT" -eq 1 ]; then
  echo "  3. Commit your edits (Perch does this about once a minute), then connect an agent:"
  echo "       \"$REPO/scripts/start-relay.sh\" \"$TARGET\""
else
  echo "  3. Agents and sync need Git. When you want them: git init, git add -A and git commit in that folder,"
  echo "     then \"$REPO/scripts/start-relay.sh\" \"$TARGET\""
fi
