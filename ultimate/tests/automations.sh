#!/bin/sh
# Automations, as the original's: the automation tool creates a cron
# schedule (its receipt names the next fire in UTC), refuses a bad cron and
# two triggers, runs a one-shot prompt run in a fresh conversation whose
# answer wakes the subscriber, fires an event trigger on that run's end,
# and a watcher writes a script whose FIRE wakes @ultimate; list, runs,
# log, pause and delete answer.
#   sh ultimate/tests/automations.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/automations.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-automations.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "automations: FAIL: $*"; tail -40 "$work/out"; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4817)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/automations/script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
post() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$2" "$url$1"; }
j="$work/home/journal.agel"

post /api/submit '{"text": "Set up the automations.", "mode": "steer"}'
wait_for 'Created A1 · Daily · cron 0 9 \* \* 1-5 UTC · scheduled · next: ....-..-..T09:00:00Z, in ' "$j"
wait_for 'cron needs five fields' "$j"
wait_for 'needs exactly one of schedule, ask, event or condition' "$j"
# the one-shot prompt run: a fresh conversation, its answer wakes @ultimate
wait_for 'conv [0-9]* automation "scout" "Ping · ' "$j"
wait_for '\[automations.finished\] Ping: pong' "$j"
# the event trigger fired on the run's end and woke its creator
wait_for '\[automations.fired\] {\\"id\\":\\"A2\\",\\"name\\":\\"OnScout' "$j"
# the watcher wrote the script and resumed it; the flag fires it once
wait_for 'Resumed A4 · Flag' "$j"
[ -x "$work/home/automations/A4/run" ] || fail "no executable run script"
touch "$work/home/automations/A4/flag.txt"
wait_for '\[automations.fired\] {\\"id\\":\\"A4\\",\\"name\\":\\"Flag\\",\\"text\\":\\"flag seen\\"' "$j"
wait_for 'auto "A4" .*"state" "done"' "$j"
# list, runs, log, pause, delete
post /api/submit '{"text": "Show them.", "mode": "steer"}'
wait_for 'Deleted A2; its files and conversations stay' "$j"
grep -q 'A3 · Ping · in 1s · done' "$j" || fail "list lacks the spent one-shot"
grep -q ' · done · pong' "$j" || fail "runs lacks the run's answer"
grep -q 'checked' "$work/home/automations/A4/output.log" || fail "the log lacks the script's output"
grep -q 'Paused A1 · Daily' "$j" || fail "pause"
page=$(curl -s "$url/?conversation=4")
printf '%s' "$page" | grep -q 'Ping · ' || fail "the run conversation does not render"
curl -s "$url/" | grep -q 'id="sidebar"\|<aside' || fail "the main page broke"
echo "automations: ok"
