#!/bin/bash
# Starts a Perch Relay for one notebook on this Mac, and prints the command that connects an agent to it.
#
#   scripts/start-relay.sh <notebook folder> [--agent NAME] [--port N]
#   scripts/start-relay.sh <notebook folder> --stop
#
# NAME is the agent's name in the notebook's history (claude-code unless given). Run it again to start the
# Relay after a restart, or with another NAME to add an agent. It answers on 127.0.0.1 only.
#
# How a change travels. The Relay works in a Git clone of its own, never in your folder, and shares changes
# through the notebook's `origin`:
#   - A notebook with an origin (GitHub, say) keeps it. The Relay clones it, and agents' changes are pushed there.
#   - A notebook with no origin gets one on this Mac: a bare repository, notebook.git, beside the Relay's config.
#     Git refuses a push into a folder that is in use, so your folder pulls from there. Perch does that about
#     once a minute; without Perch, run `git pull` in the notebook.
#
# Everything it makes is in ~/.config/perch/relays/<name>-<number>/ (PERCH_RELAYS_DIR moves that): the config,
# the clone, the log and tokens/<NAME>. The folder and its files are readable by you only. Tokens are never
# printed. It touches no other Relay's config. Tests: python3 scripts/test_starter.py
set -euo pipefail
umask 077
usage() { sed -n '4,5p' "$0" | sed 's/^# *//' >&2; exit 2; }
stop() { echo "$1" >&2; exit 1; }

NOTEBOOK="" AGENT="claude-code" PORT="" STOP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --agent) [ $# -ge 2 ] || usage; AGENT="$2"; shift 2 ;;
    --port) [ $# -ge 2 ] || usage; PORT="$2"; shift 2 ;;
    --stop) STOP=1; shift ;;
    ""|-*) usage ;;
    *) [ -z "$NOTEBOOK" ] || usage; NOTEBOOK="$1"; shift ;;
  esac
done
[ -n "$NOTEBOOK" ] || usage
[[ "$AGENT" =~ ^[a-z][a-z0-9-]{1,30}$ ]] || stop "Agent names are lowercase letters, digits and dashes, like claude-code."
if [ -n "$PORT" ]; then
  [[ "$PORT" =~ ^[1-9][0-9]{3,4}$ ]] && [ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || stop "Give a port from 1024 to 65535."
fi
[ -d "$NOTEBOOK" ] || stop "There is no folder at $NOTEBOOK. Make a notebook with scripts/new-notebook.sh."
NOTEBOOK="$(cd "$NOTEBOOK" && pwd -P)"
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
RELAY="$REPO/Relay"
SERVER="$RELAY/dist/src/index.js"

# One folder per notebook, named from its path. A folder this script didn't make has no marker, and is left alone.
RELAYS="${PERCH_RELAYS_DIR:-$HOME/.config/perch/relays}"
case "$RELAYS" in /*) ;; *) stop "PERCH_RELAYS_DIR must be a full path." ;; esac
SLUG="$(basename "$NOTEBOOK" | LC_ALL=C tr -cs 'A-Za-z0-9\n' '-' | sed 's/^-*//; s/-*$//')"
STATE="$RELAYS/${SLUG:-notebook}-$(printf %s "$NOTEBOOK" | cksum | cut -d' ' -f1)"
MARKER="$STATE/made-by-start-relay"
export PERCH_RELAY_CONFIG="$STATE/relay.config.json"
CLONE="$STATE/clone" HUB="$STATE/notebook.git" LOG="$STATE/relay.log" TOKEN="$STATE/tokens/$AGENT"

# The Relay this script started, if it still runs. A process number can be used again by something else, so
# the start time has to match too.
started() { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null || true; }
running() {
  [ -f "$STATE/relay.pid" ] || return 1
  local pid when
  { read -r pid; read -r when; } < "$STATE/relay.pid" || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] && [ -n "$when" ] && [ "$(started "$pid" | xargs)" = "$when" ] || return 1
  PID="$pid"
}
stop_relay() {
  running || return 0
  kill "$PID"
  for _ in $(seq 1 50); do running || break; sleep 0.1; done
  ! running || stop "The Relay (process $PID) didn't stop. Nothing else was changed."
  rm -f "$STATE/relay.pid"
}
if [ "$STOP" -eq 1 ]; then
  if running; then stop_relay; echo "Stopped the Relay for $NOTEBOOK."; else echo "No Relay started by this script is running for $NOTEBOOK."; fi
  exit 0
fi

# 1. What this needs.
for tool in git node npm curl; do
  command -v "$tool" >/dev/null 2>&1 || stop "$tool isn't installed. The Relay needs Git and Node 22.13 or later (brew install node)."
done
node -e 'const [a, b] = process.versions.node.split(".").map(Number); process.exit(a > 22 || (a === 22 && b >= 13) ? 0 : 1)' \
  || stop "The Relay needs Node 22.13 or later. This is $(node --version)."
[ "$(git -C "$NOTEBOOK" rev-parse --show-toplevel 2>/dev/null || true)" = "$NOTEBOOK" ] || stop "$NOTEBOOK isn't a Git repository of its own, which the Relay needs. Run:
  cd \"$NOTEBOOK\" && git init -b main && git add -A && git commit -m \"Start the notebook\""
BRANCH="$(git -C "$NOTEBOOK" symbolic-ref --quiet --short HEAD)" || stop "The notebook isn't on a branch. Check one out first, such as: git switch main"
git -C "$NOTEBOOK" rev-parse --quiet --verify HEAD >/dev/null || stop "The notebook has no commit yet. Run: cd \"$NOTEBOOK\" && git add -A && git commit -m \"Start the notebook\""
case "$STATE/" in "$NOTEBOOK"/*|"$REPO"/*) stop "The Relay's files can't be inside the notebook or Perch's repository. Change PERCH_RELAYS_DIR." ;; esac
if [ -e "$STATE" ] && [ ! -f "$MARKER" ] && [ -n "$(ls -A "$STATE")" ]; then
  stop "$STATE exists and this script didn't make it. Nothing was changed."
fi
# An origin that is another working folder would refuse every push.
ORIGIN="$(git -C "$NOTEBOOK" remote get-url origin 2>/dev/null || true)"
if [ -n "$ORIGIN" ] && [ "$ORIGIN" != "$HUB" ]; then
  if [ "$(cd "$NOTEBOOK" && git -C "$ORIGIN" rev-parse --is-bare-repository 2>/dev/null || true)" = false ]; then
    stop "The notebook's origin is another folder that is in use, and Git refuses pushes into one. Start the Relay on that folder instead, or give the notebook a bare repository as its origin."
  fi
fi

mkdir -p "$STATE/tokens"
chmod 700 "$STATE" "$STATE/tokens"
printf '%s\n' "$NOTEBOOK" > "$MARKER"

# 2. Build the Relay.
echo "Building the Relay..."
if [ ! -f "$RELAY/node_modules/.package-lock.json" ] || [ "$RELAY/package-lock.json" -nt "$RELAY/node_modules/.package-lock.json" ]; then
  (cd "$RELAY" && npm ci --no-audit --no-fund) > "$STATE/build.log" 2>&1 || stop "npm ci failed. See $STATE/build.log"
fi
(cd "$RELAY" && npm run build) >> "$STATE/build.log" 2>&1 || stop "The Relay didn't build. See $STATE/build.log"

# 3. The way changes travel. Git's messages can hold a login written into an address, so it is cut out.
clean() { sed -E 's#://[^/@ ]*@#://#g' >&2; }
export GIT_TERMINAL_PROMPT=0
if [ -z "$ORIGIN" ]; then
  git -C "$NOTEBOOK" remote add origin "$HUB"
  ORIGIN="$HUB"
  echo "Added an origin to the notebook, on this Mac: $HUB"
fi
if [ "$ORIGIN" = "$HUB" ]; then
  if [ ! -d "$HUB" ]; then
    git init -q --bare "$HUB.new"
    git -C "$HUB.new" symbolic-ref HEAD "refs/heads/$BRANCH"
    mv "$HUB.new" "$HUB"
  fi
  # The first push only. After that the notebook and the hub meet by pulling, as with any origin.
  git -C "$HUB" rev-parse --quiet --verify "refs/heads/$BRANCH" >/dev/null \
    || git -C "$NOTEBOOK" push -q -u origin "$BRANCH" 2> >(clean) || stop "Couldn't copy the notebook to $HUB."
fi
if [ ! -d "$CLONE" ]; then
  rm -rf "$CLONE.new"
  (cd "$NOTEBOOK" && git clone -q --branch "$BRANCH" "$ORIGIN" "$CLONE.new") 2> >(clean) \
    || stop "Couldn't clone branch $BRANCH from the notebook's origin. Check that \"git -C '$NOTEBOOK' push -u origin $BRANCH\" works here without asking for a password."
  mv "$CLONE.new" "$CLONE"
fi
# The clone follows the notebook's branch and origin as they were on the first run.
[ "$(git -C "$CLONE" symbolic-ref --quiet --short HEAD || true)" = "$BRANCH" ] \
  || stop "The Relay's clone is on another branch than the notebook ($BRANCH). Switch the notebook back, or switch $CLONE too."
CLONED="$(git -C "$CLONE" remote get-url origin)"
[ "$CLONED" = "$ORIGIN" ] || [[ "$ORIGIN" != /* && "$ORIGIN" != *:* ]] \
  || stop "The notebook's origin has changed since the Relay cloned it. Point the clone at the new one:
  git -C '$CLONE' remote set-url origin \"\$(git -C '$NOTEBOOK' remote get-url origin)\""

# 4. The config and this agent's token. The Relay stores only the token's hash.
relay() { node "$SERVER" "$@"; }
RESTART=0
if [ ! -f "$PERCH_RELAY_CONFIG" ]; then relay init "$CLONE" >/dev/null; RESTART=1; fi
RESULT="$(node - "$PERCH_RELAY_CONFIG" "$PORT" "$AGENT" <<'JS'
const fs = require("node:fs");
const [file, port, agent] = process.argv.slice(2);
const before = fs.readFileSync(file, "utf8");
const config = JSON.parse(before);
config.host = "127.0.0.1";
if (port) config.port = Number(port);
// Perch's own defaults, and this Mac's time zone. Whatever you set by hand stays.
config.ownerId ??= "me";
config.areas ??= ["Personal", "Work"];
config.timeZone ??= Intl.DateTimeFormat().resolvedOptions().timeZone;
const after = JSON.stringify(config, null, 2) + "\n";
if (after !== before) fs.writeFileSync(file, after, { mode: 0o600 });
console.log(config.port, after !== before ? 1 : 0, config.agents.some((a) => a.name === agent) ? 1 : 0);
JS
)" || stop "Couldn't read $PERCH_RELAY_CONFIG. It has to be valid JSON."
read -r PORT CHANGED KNOWN <<< "$RESULT"
[ "$CHANGED" -eq 0 ] || RESTART=1
if [ "$KNOWN" -eq 0 ] || [ ! -s "$TOKEN" ]; then
  if [ "$KNOWN" -eq 1 ]; then
    relay remove-agent "$AGENT" >/dev/null
    echo "$AGENT's token file was missing, so it gets a new token. The old one stops working."
  fi
  relay add-agent "$AGENT" | grep '^perch_' > "$TOKEN" || stop "Couldn't make a token for $AGENT."
  RESTART=1
fi
chmod 600 "$PERCH_RELAY_CONFIG" "$TOKEN"

# 5. Start it, unless it already runs with this config and this build.
BUILD="$(find "$RELAY/dist/src" -name '*.js' -type f | LC_ALL=C sort | tr '\n' '\0' | xargs -0 cat | cksum)"
[ "$(cat "$STATE/relay.build" 2>/dev/null || true)" = "$BUILD" ] || RESTART=1
[ "$RESTART" -eq 0 ] || stop_relay
if ! running; then
  if curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$PORT/" || nc -z 127.0.0.1 "$PORT" >/dev/null 2>&1; then
    stop "Something else is using port $PORT. Try again with another one, such as --port $((PORT < 65535 ? PORT + 1 : 8787))."
  fi
  nohup node "$SERVER" serve > "$LOG" 2>&1 < /dev/null &
  PID=$!
  disown "$PID" 2>/dev/null || true
  printf '%s\n%s\n' "$PID" "$(started "$PID" | xargs)" > "$STATE/relay.pid"
  printf '%s\n' "$BUILD" > "$STATE/relay.build"
fi
# Ready when it answers this token, which also proves that it is this Relay. The token goes from its file into
# the request, never onto a command line.
READY=0
for _ in $(seq 1 60); do
  running || stop "The Relay stopped. See $LOG"
  if node - "$TOKEN" "$PORT" 2>/dev/null <<'JS'
const token = require("node:fs").readFileSync(process.argv[2], "utf8").trim();
fetch(`http://127.0.0.1:${process.argv[3]}/api/presence`, { headers: { authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(2000) })
  .then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1));
JS
  then READY=1; break; fi
  sleep 0.5
done
[ "$READY" -eq 1 ] || stop "The Relay didn't answer on port $PORT. See $LOG"

# 6. What to do next.
quote() { printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"; }
SELF="$(quote "$REPO/scripts/start-relay.sh") $(quote "$NOTEBOOK")"
echo
echo "The Relay is running on http://127.0.0.1:$PORT (this Mac only, until the Mac restarts)."
if [ "$ORIGIN" = "$HUB" ]; then
  echo "Agents' changes reach your folder when Perch syncs it, about once a minute, or when you run git pull there."
else
  echo "Agents' changes are pushed to the notebook's own origin. Your folder gets them when Perch syncs it, or with git pull."
fi
if [ -n "$(git -C "$NOTEBOOK" status --porcelain)" ]; then
  echo "The notebook has changes that aren't committed. Agents see them once Perch syncs, or after you commit and push."
elif [ -n "$(git -C "$NOTEBOOK" log --oneline "$BRANCH" --not --remotes=origin 2>/dev/null)" ]; then
  echo "The notebook has commits that aren't pushed. Agents see them once Perch syncs, or after git push."
fi
echo
if [ "$AGENT" = perch-app ]; then
  echo "To see agents in Perch: Settings, Agents. Enter http://127.0.0.1:$PORT and paste the token, which this copies:"
  echo "  pbcopy < $(quote "$TOKEN")"
else
  echo "Connect Claude Code as $AGENT. The command names the token's file, not the token:"
  echo
  echo "  claude mcp add --scope user perch --env $(quote "PERCH_URL=http://127.0.0.1:$PORT/mcp") --env $(quote "PERCH_TOKEN_FILE=$TOKEN") -- node $(quote "$RELAY/bridge/bridge.mjs")"
  echo
  echo "Then start a new session and ask: \"Call Perch's guide tool. What does start_here say?\""
fi
echo
echo "Add an agent:  $SELF --agent another-name"
echo "Stop:          $SELF --stop"
echo "Log:           $LOG"
