#!/bin/sh
# Keep-warm holds its pings while Ultimate is paused (by Pause or a rate
# limit): a seeded Claude Code session for @ultimate whose ping is due
# shows "Held: Ultimate is paused" in the keep-warm popover and the
# stand-in claude gets no ping; after Play the hold is gone.
#   sh ultimate/tests/keep-warm-pause.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/keep-warm-pause.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-keep-warm-pause.XXXXXX")
pid=""
sse=""
cleanup() { [ -n "$sse" ] && kill "$sse" 2>/dev/null; [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi" KEEP_WARM_LOG="$work/claude"
export PATH="$here/keep-warm:$PATH" AGEL_HOST="$host"
fail() { echo "keep-warm-pause: FAIL: $*"; tail -30 "$work/out"; exit 1; }
mkdir -p "$work/project" "$work/user" "$work/home" "$HOME"
git -C "$work/project" init -q -b main
printf '{"keepWarm": {"afterMs": 1000, "coldMs": 600000}}\n' > "$work/user/settings.json"
now=$(python3 -c 'import time; print(int(time.time()*1000))')
printf '{"2": {"at": %s, "sid": "11111111-1111-4111-8111-111111111111", "system": "s"}}\n' "$((now - 5000))" > "$work/home/claude-sessions.json"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
url="http://127.0.0.1:$port"
"$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" --home "$work/home" \
  --user-dir "$work/user" --provider claude-code --model test-model > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
curl -s -N --max-time 120 "$url/events?c=2" > "$work/events" &
sse=$!
n=0; until grep -q 'event: hello' "$work/events" 2>/dev/null; do n=$((n + 1)); [ $n -lt 200 ] || fail "no event stream"; sleep 0.05; done
sid=$(grep -m1 -A1 'event: hello' "$work/events" | sed -n 's/^data: //p')
post() { body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/; s/{, /{/"); curl -s --max-time 30 -o "$work/last" -H 'Content-Type: application/json' -d "$body" "$url$1"; }
pop() { : > "$work/events"; post /api/dialog '{"name": "keep-warm"}'; n=0; until grep -q 'Keep @ultimate warm<' "$work/events"; do n=$((n + 1)); [ $n -lt 200 ] || fail "no popover"; sleep 0.05; done; cat "$work/events"; post /api/dialog '{"name": ""}'; }
post /api/pause '{}'
n=0; until grep -q 'choose "paused" #t' "$work/home/journal.agel" 2>/dev/null; do n=$((n + 1)); [ $n -lt 200 ] || fail "did not pause"; sleep 0.05; done
sleep 2
pop | grep -q 'Held: Ultimate is paused' || fail "the popover does not show the pause hold"
if grep -q ping "$work/claude.calls" 2>/dev/null; then fail "pinged while paused"; fi
post /api/pause '{}'
n=0; until grep -q 'choose "paused" #f' "$work/home/journal.agel" 2>/dev/null; do n=$((n + 1)); [ $n -lt 200 ] || fail "did not play"; sleep 0.05; done
if pop | grep -q 'Ultimate is paused'; then fail "still held after Play"; fi
echo "keep-warm-pause: ok"
