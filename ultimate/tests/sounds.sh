#!/bin/sh
# Sounds' server side, as the original's: Finished sounds for @ultimate's
# answer to typed input only; Failed when its run errors; each event has an
# id; the sound of agents gets start, tool (by role and kind) and stop
# happenings; switching a notification off silences it; the narrator's
# local voice gets the line on stdin and its audio comes back as base64;
# without a local voice the narrate route refuses.
#   sh ultimate/tests/sounds.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/sounds.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-sounds.XXXXXX")
pid=""; spid=""
cleanup() { for p in $pid $spid; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null || true; done; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "sounds: FAIL: $*"; tail -20 "$work/out"; exit 1; }
mkdir -p "$work/project" "$work/user" "$HOME"
echo hi > "$work/project/a.txt"
start() {
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  url="http://127.0.0.1:$port"
  AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
    --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/sounds/script.agel" > "$work/out" 2>&1 &
  pid=$!
  n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
  curl -sN "$url/events?conversation=2" > "$work/events" 2>/dev/null &
  spid=$!
  sleep 1
}
stop() { for p in $pid $spid; do kill "$p" 2>/dev/null || true; wait "$p" 2>/dev/null || true; done; pid=""; spid=""; }
post() { curl -s --max-time 30 -H "Content-Type: application/json" -d "$2" "$url$1" || true; }
wait_for() { n=0; until grep -q "$1" "$2" 2>/dev/null; do n=$((n + 1)); [ $n -lt 300 ] || fail "timed out waiting for '$1'"; sleep 0.1; done; }
count() { grep -c "$1" "$work/events" 2>/dev/null || true; }

printf '{"sounds": {"voice": "local", "command": ["%s"]}}' "$here/sounds/say.sh" > "$work/user/settings.json"
start
curl -s "$url/" | grep -q 'data-action="sounds-open"' || fail "no sounds in the status bar"
curl -s "$url/api/sounds" | grep -q '"narrator":false' || fail "the narrator should be off by default"
# 1. a typed question: start, stop and Finished with an id
post /api/submit '{"text": "What is it?"}' > /dev/null
wait_for '"kind":"finished"' "$work/events"
grep '"kind":"finished"' "$work/events" | grep -q '"id":"[0-9]*-[0-9]*"' || fail "the event has no id"
grep -q '"kind":"start","role":"ultimate"' "$work/events" || fail "no start happening"
grep -q '"kind":"stop","role":"ultimate"' "$work/events" || fail "no stop happening"
# 2. a tool call is a happening by role and kind
post /api/submit '{"text": "Read a.txt"}' > /dev/null
wait_for '"tool":"read"' "$work/events"
grep -q '"kind":"tool","role":"ultimate","tool":"read"' "$work/events" || fail "the tool happening is wrong: $(grep tool "$work/events" | head -2)"
wait_for 'Read it.' "$work/home/journal.agel"
sleep 0.5
[ "$(count '"kind":"finished"')" = 2 ] || fail "expected two Finished events, got $(count '"kind":"finished"')"
# 3. Finished switched off: no event; a failed run is Failed
post /api/choose '{"key": "sounds-off-finished", "value": "off"}' > /dev/null
curl -s "$url/api/sounds" | grep -q '"off":\["finished"\]' || fail "the switch did not stick"
post /api/submit '{"text": "Break"}' > /dev/null
wait_for '"kind":"failed"' "$work/events"
[ "$(count '"kind":"finished"')" = 2 ] || fail "Finished sounded while switched off"
# 4. the narrator's local voice
id=$(post /api/narrate '{"text": "Ultimate has a question."}' | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
[ -n "$id" ] || fail "narrate did not start"
n=0; while :; do r=$(curl -s "$url/api/narrate?id=$id"); case "$r" in *pending*) n=$((n+1)); [ $n -lt 100 ] || fail "narrate timed out"; sleep 0.1;; *) break;; esac; done
pcm=$(printf "%s" "$r" | sed -n "s/.*\"pcm\":\"\([^\"]*\)\".*/\1/p" | base64 -d 2>/dev/null || true)
[ "$pcm" = "PCM:Ultimate has a question." ] || fail "local voice: $r"
stop
printf '{}' > "$work/user/settings.json"
start
post /api/narrate '{"text": "Hi."}' | grep -q 'No local voice' || fail "narrate without a local voice was not refused"
stop
echo "sounds: ok"
