#!/bin/sh
# Dictation's server side, as the original's: status says whether a
# transcriber is set up; a take posted as base64 is transcribed in the
# background by the local command from the user's settings (its stdout is
# the text) and fetched by take id; failures and empty or oversized takes
# answer an error; without a command or key the status is unavailable.
#   sh ultimate/tests/dictation.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/dictation.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-dictation.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
unset OPENAI_API_KEY || true
fail() { echo "dictation: FAIL: $*"; tail -20 "$work/out"; exit 1; }
mkdir -p "$work/project" "$work/user" "$HOME"
start() {
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  url="http://127.0.0.1:$port"
  AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
    --home "$work/home" --user-dir "$work/user" --provider scripted > "$work/out" 2>&1 &
  pid=$!
  n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
}
stop() { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null || true; pid=""; }
post() { curl -s --max-time 30 -H 'Content-Type: application/json' -d "$2" "$url$1"; }
take() { # base64 audio, mime -> transcript or error JSON
  id=$(post /api/transcribe "{\"audio\": \"$1\", \"mimeType\": \"$2\"}" | sed -n 's/.*"take":\([0-9]*\).*/\1/p')
  [ -n "$id" ] || { echo "no-take"; return; }
  n=0; while :; do r=$(curl -s "$url/api/transcribe?take=$id"); case "$r" in *pending*) n=$((n+1)); [ $n -lt 100 ] || { echo timeout; return; }; sleep 0.1;; *) echo "$r"; return;; esac; done
}

# ---- 1. nothing set up: unavailable, the mic is dimmed, posts are refused
start
curl -s "$url/api/dictation/status" | grep -q '"available":false' || fail "status should be unavailable"
curl -s "$url/" | grep -q 'data-unavailable' || fail "the mic is not dimmed"
post /api/transcribe '{"audio": "aGk=", "mimeType": "audio/webm"}' | grep -q 'OPENAI_API_KEY' || fail "a take without a transcriber was not refused"
stop

# ---- 2. a local command: the take's file is its last argument
printf '{"dictation": {"command": "printf \\"heard: \\"; cat"}}' > "$work/user/settings.json"
start
curl -s "$url/api/dictation/status" | grep -q '"local":true' || fail "status should say local"
audio=$(printf 'hello from the mic' | base64)
r=$(take "$audio" "audio/webm;codecs=opus")
printf '%s' "$r" | grep -q '"text":"heard: hello from the mic"' || fail "transcript: $r"
r=$(take "$audio" "audio/mp4")
printf '%s' "$r" | grep -q 'heard: hello' || fail "mp4 transcript: $r"
post /api/transcribe '{"audio": "", "mimeType": "audio/webm"}' | grep -q 'The take is empty' || fail "an empty take was not refused"
ls "$work/home/dictation" 2>/dev/null | grep -q take && fail "take folders were left behind"
stop

# ---- 3. a failing command fails the take with its reason
printf '{"dictation": {"command": "echo broken >&2; exit 2"}}' > "$work/user/settings.json"
start
r=$(take "$audio" "audio/webm")
printf '%s' "$r" | grep -q 'The local transcriber failed: broken' || fail "failure: $r"
stop
echo "dictation: ok"
