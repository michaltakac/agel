#!/bin/sh
# The Activity tab, as the original's: a durable feed of landings, branches,
# roots and notices (here an extension hook that fails), errors tinted and
# counted as problems, kind chips, a time range and Load older.
#   sh ultimate/tests/activity.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/activity.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-activity.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "activity: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user/extensions" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
printf '(defextension "boom" "A hook that fails." #t)\n(on (quote input) (fn (c) (car 5)))\n' > "$work/user/extensions/boom.agel"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4827)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/activity-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
j="$work/home/journal.agel"
curl -s -N --max-time 200 "$url/events?c=2" > "$work/events" &
wait_for 'event: hello' "$work/events"
sid=$(grep -m1 -A1 'event: hello' "$work/events" | sed -n 's/^data: //p')
post() { body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/; s/{, /{/"); curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$body" "$url$1" || true; }
expect() { printf '%s' "$1" | grep -qF -- "$2" || fail "$3"; }
panel() { curl -s "$url/?panel=activity"; }

post /api/submit '{"text": "Add b.txt.", "mode": "steer"}'
wait_for 'Submitted b.txt for landing.' "$j"
n=0; until panel | grep -q 'data-activity="landed"'; do n=$((n + 1)); [ $n -lt 400 ] || fail "no landing in the feed: $(grep -o '(feed[^)]*' "$j" | head)"; sleep 0.05; done
p=$(panel)
expect "$p" 'data-activity-panel' "the panel"
expect "$p" 'data-activity="branch"' "the branch"
expect "$p" 'Feature B' "the branch's title"
expect "$p" '→ main' "the landing's target"
expect "$p" 'data-activity="notice" data-tone="error"' "the failing hook as an error notice"
expect "$p" 'hook input: ' "the notice names the hook"
expect "$p" 'data-problems="1"' "one problem counted"
grep -q ' feed [0-9]' "$j" || fail "the feed is not in the journal"
# chips and range, per page
post /api/panel '{"tab": "activity"}'
post /api/activity-filter '{"value": "problems"}'
wait_for 'aria-checked="true">problems' "$work/events"
post /api/activity-filter '{"value": "landed"}'
post /api/activity-range '{"value": "24h"}'
wait_for 'the last 24h' "$work/events"
# the feed survives a restart
kill "$pid"; wait "$pid" 2>/dev/null || true
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/activity-script.agel" > "$work/out2" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not restart"; sleep 0.1; done
expect "$(panel)" 'data-activity="landed"' "the landing after a restart"
echo "activity: ok"
