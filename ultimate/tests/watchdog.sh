#!/bin/sh
# The watchdog, as the original's: a temporary provider error gets
# continuations after 1, 5, 15 and 30 minutes (a minute is 300 ms here) and
# the run picks up from the same history; after the fourth failed
# continuation the owner gets a report counting them, with the last tool
# step; a broken login is reported at once with a hint, and @ultimate's own
# failure is a note in its own transcript.
#   sh ultimate/tests/watchdog.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/watchdog.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-watchdog.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi" ULTIMATE_WATCHDOG_MINUTE_MS=300
fail() { echo "watchdog: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 900 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4816)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/watchdog/script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
post() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$2" "$url$1"; }
j="$work/home/journal.agel"

# ---- 1. a temporary error: one continuation, then the answer
post /api/submit '{"text": "Hello", "mode": "steer"}'
wait_for 'Watchdog continues the run in 1 min (continuation 1 of 4)' "$j"
grep -q 'Answered after the watchdog continued' "$j" && fail "it continued before the delay"
wait_for 'Answered after the watchdog continued' "$j"
wait_for 'watchdog-retry 2 nil)' "$j"

# ---- 2. a subagent that keeps failing: four continuations, then a report
post /api/submit '{"text": "Start a scout.", "mode": "steer"}'
wait_for '(continuation 4 of 4)' "$j"
wait_for 'failed after 4 continuations' "$j"
grep -q '#3 (Read a.txt.) failed after 4 continuations: .*503.* · last step: read' "$j" || fail "the report lacks the count, error or last step"
wait_for 'Noted the scout' "$j"

# ---- 3. a broken login: reported at once, @ultimate's own as a note there
post /api/submit '{"text": "Again", "mode": "steer"}'
wait_for 'login is broken: log in to scripted again, then message #2 to continue' "$j"
grep -q 'Watchdog continues the run in 1 min (continuation 1 of 4)' "$j" && [ "$(grep -c 'continuation 1 of 4' "$j")" -gt 2 ] && fail "a login failure was continued"
curl -s "$url/api/status" | grep -q '"failures":\[{"conversation":2' || fail "status lacks the newest failure"
echo "watchdog: ok"
