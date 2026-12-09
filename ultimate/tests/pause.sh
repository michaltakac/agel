#!/bin/sh
# The pause at a rate limit, as the original's: a 429 from the provider
# pauses the instance and holds the run (a card in @ultimate's transcript,
# "Rate limited · provider" on the status line); nothing retries until
# Play, which notes how long the run waited and lets it continue; with
# Play by itself on, the next limit plays by itself after the delay (a
# minute is 400 ms here); a Pause the user pressed never plays by itself.
#   sh ultimate/tests/pause.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/pause.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-pause.XXXXXX")
pid=""
sse=""
cleanup() { [ -n "$sse" ] && kill "$sse" 2>/dev/null; [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi" ULTIMATE_PAUSE_MINUTE_MS=400
fail() { echo "pause: FAIL: $*"; tail -30 "$work/out"; exit 1; }
expect() { printf '%s' "$1" | grep -q -- "$2" || fail "$3: no '$2'"; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4815)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/pause-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
curl -s -N --max-time 300 "$url/events?c=2" > "$work/events" &
sse=$!
wait_for 'event: hello' "$work/events"
sid=$(grep -m1 -A1 'event: hello' "$work/events" | sed -n 's/^data: //p')
post() { # path json, as the page the event stream opened
  body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/; s/{, /{/")
  code=$(curl -s --max-time 30 -o "$work/last-post" -w '%{http_code}' -H 'Content-Type: application/json' -d "$body" "$url$1")
  case "$code" in 2*) ;; *) fail "POST $1 answered $code: $(cat "$work/last-post")" ;; esac
}
j="$work/home/journal.agel"

# ---- 1. a 429 pauses and holds the run
post /api/pause-autoplay '{}'
wait_for 'choose "pause-autoplay" "off")' "$j"
post /api/submit '{"text": "Hello", "mode": "steer"}'
wait_for ' pause-set "limit"' "$j"
page=$(curl -s "$url/?c=2")
expect "$page" 'data-pause-limit' "the rate-limit card"
expect "$page" 'rate limited · Ultimate paused' "the card's line"
expect "$page" 'Rate limited<span class="max-md:hidden"> · scripted' "the status chip"
expect "$page" 'data-pause-play' "Play on the status line"
post /api/dialog '{"name": "pause"}'
wait_for 'data-pause-limit-detail' "$work/events"
pop=$(cat "$work/events")
expect "$pop" 'nothing retries until Play' "no auto-play while it is off"
expect "$pop" 'held runs continue where they stopped on Play' "held runs"
expect "$pop" 'Play by itself after' "the auto-play setting"
post /api/dialog '{"name": ""}'
sleep 1
grep -q 'Answered after Play' "$j" && fail "the held run retried before Play"

# ---- 2. Play: the run continues, with a note of the wait
post /api/pause '{}'
wait_for 'Answered after Play' "$j"
wait_for 'the run continued after Play' "$j"
grep -q 'choose "paused" #f)' "$j" || fail "Play did not lift the pause"

# ---- 3. Play by itself after the delay (1 "minute" = 400 ms)
post /api/pause-autoplay '{"on": "1", "minutes": "1"}'
wait_for 'choose "pause-autoplay" 1)' "$j"
post /api/submit '{"text": "Again", "mode": "steer"}'
wait_for 'Answered after playing by itself' "$j"
wait_for 'Ultimate played by itself' "$j"
wait_for 'the run continued after Ultimate played by itself' "$j"
expect "$(curl -s "$url/?c=2")" 'data-pause-autoplayed' "the auto-play divider"

# ---- 4. a Pause the user pressed waits for the user
post /api/pause '{}'
sleep 1
grep -q 'choose "paused" #f)' "$j" || fail "no earlier Play"
[ "$(grep -c 'choose "paused" #f)' "$j")" = 2 ] || fail "a manual Pause played by itself"
post /api/pause '{}'
[ "$(grep -c 'choose "paused" #f)' "$j")" = 3 ] || fail "Play after a manual Pause"
echo "pause: ok"
