#!/bin/sh
# Read aloud's server side, as the original's: the speaker sits on agent
# answers only and the page gets the answer's Markdown; the Speech setting
# defaults to OpenAI when its key is set, else the system voice; /api/speak
# routes lowercase voices to OpenAI and capitalised ones to Gemini, each
# with its own key, and answers PCM as base64; unknown voices and missing
# keys are refused.
#   sh ultimate/tests/read-aloud.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/read-aloud.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-read-aloud.XXXXXX")
pid=""; vpid=""
cleanup() { for p in $pid $vpid; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null || true; done; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
unset OPENAI_API_KEY GEMINI_API_KEY || true
fail() { echo "read-aloud: FAIL: $*"; tail -20 "$work/out"; exit 1; }
mkdir -p "$work/project" "$work/user" "$HOME"
python3 "$here/read-aloud/voices.py" > "$work/voices.port" 2>"$work/voices.err" &
vpid=$!
n=0; until [ -s "$work/voices.port" ]; do n=$((n + 1)); [ $n -lt 100 ] || fail "no voice server"; sleep 0.1; done
export ULTIMATE_OPENAI_URL="http://127.0.0.1:$(cat "$work/voices.port")" ULTIMATE_GEMINI_URL="http://127.0.0.1:$(cat "$work/voices.port")"
start() {
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  url="http://127.0.0.1:$port"
  AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
    --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/read-aloud/script.agel" > "$work/out" 2>&1 &
  pid=$!
  n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
}
stop() { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null || true; pid=""; }
post() { curl -s --max-time 30 -H 'Content-Type: application/json' -d "$2" "$url$1"; }
speak() { # text voice -> the answer
  id=$(post /api/speak "{\"text\": \"$1\", \"voice\": \"$2\"}" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
  [ -n "$id" ] || { post /api/speak "{\"text\": \"$1\", \"voice\": \"$2\"}"; return; }
  n=0; while :; do r=$(curl -s "$url/api/speak?id=$id"); case "$r" in *pending*) n=$((n+1)); [ $n -lt 150 ] || { echo timeout; return; }; sleep 0.1;; *) echo "$r"; return;; esac; done
}
wait_for() { n=0; until grep -q "$1" "$2" 2>/dev/null; do n=$((n + 1)); [ $n -lt 300 ] || fail "timed out waiting for '$1'"; sleep 0.1; done; }

# ---- 1. no keys: the system voice; server voices refused
start
curl -s "$url/api/speech" | grep -q '"voice":"system"' || fail "the default without a key should be the system voice"
speak "Hello there." cedar | grep -q 'Add OPENAI_API_KEY' || fail "OpenAI without a key was not refused"
speak "Hello there." Charon | grep -q 'Add GEMINI_API_KEY' || fail "Gemini without a key was not refused"
# the speaker: agent answers only, and the page gets the Markdown
post /api/submit '{"text": "Explain it"}' > /dev/null
wait_for 'Done reading' "$work/home/journal.agel"
page=$(curl -s "$url/?conversation=2")
[ "$(printf '%s' "$page" | grep -o 'data-action="speak"' | wc -l | tr -d ' ')" = 1 ] || fail "the speaker should be on the one agent answer only"
entry=$(printf '%s' "$page" | sed -n 's/.*data-action="speak" data-conv="2" data-entry="\([0-9]*\)".*/\1/p' | head -1)
curl -s "$url/api/read-aloud/text?conversation=2&entry=$entry" | grep -q 'Read \*\*this\*\* answer' || fail "no Markdown for the answer"
curl -s "$url/api/read-aloud/text?conversation=2&entry=1" | grep -q 'No such answer' || fail "a non-answer was served"
stop

# ---- 2. keys: OpenAI by default; each voice goes to its provider
start
post /api/secret-set '{"name": "OPENAI_API_KEY", "value": "sk-test"}' > /dev/null
post /api/secret-set '{"name": "GEMINI_API_KEY", "value": "g-test"}' > /dev/null
curl -s "$url/api/speech" | grep -q '"voice":"openai"' || fail "the default with a key should be OpenAI: $(curl -s "$url/api/speech")"
r=$(speak "Hello there." cedar)
pcm=$(printf '%s' "$r" | sed -n 's/.*"pcm":"\([^"]*\)".*/\1/p' | base64 -d 2>/dev/null || true)
[ "$pcm" = "OPENAI:cedar:Hello there." ] || fail "OpenAI audio: $r"
r=$(speak "Guten Tag." Kore)
pcm=$(printf '%s' "$r" | sed -n 's/.*"pcm":"\([^"]*\)".*/\1/p' | base64 -d 2>/dev/null || true)
[ "$pcm" = "GEMINI:Kore:Guten Tag." ] || fail "Gemini audio: $r"
speak "Hi." robot | grep -q 'Unknown voice' || fail "an unknown voice was accepted"
post /api/choose '{"key": "speech-voice", "value": "gemini"}' > /dev/null
curl -s "$url/api/speech" | grep -q '"voice":"gemini"' || fail "the voice choice did not stick"
grep -q 'sk-test\|g-test' "$work/out" && fail "a key was logged"
speak "Hi." system | grep -q 'The system voice plays only in a browser' || fail "the system voice was spoken on the server"
speak "Hi." elsewhere:one | grep -q 'Voice provider elsewhere is not installed or is off' || fail "a missing provider was not refused"
speak "Hi." openai:robot | grep -q 'OpenAI has no voice robot' || fail "an unknown voice of a provider was accepted"
stop

# ---- 3. a user's own voice: a local program, chosen, spoken with no page open
mkdir -p "$work/user/extensions"
cat > "$work/user/extensions/my-voice.agel" <<'EOF'
(defextension "my-voice" "A local voice." #t)
(defvoice (dict 'id "my-voice" 'label "My voice" 'voices '(("low" "Low") ("high" "High")) 'local #t 'mime "audio/wav"
  'command (fn (text voice) (list "printf" "%s" (cat "WAVE:" (cat voice (cat ":" text)))))))
(defaction "say-hello" (fn (body page) (speak! "Good morning." nil (fn (audio why) (commit (list 'feed 1 'notice nil 'info (if audio (str (list "spoke " (get audio 'mime) " " (get audio 'data))) why) nil))))))
EOF
start
curl -s "$url/api/speech" | grep -q '"id":"my-voice","label":"My voice","voices":\[{"id":"low","label":"Low"},{"id":"high","label":"High"}\],"voice":"low","ready":true,"local":true' || fail "the voice is not listed: $(curl -s "$url/api/speech")"
r=$(speak "It works." my-voice:high)
[ "$(printf '%s' "$r" | sed -n 's/.*"audio":"\([^"]*\)".*/\1/p' | base64 -d)" = "WAVE:high:It works." ] || fail "the local voice: $r"
printf '%s' "$r" | grep -q '"mime":"audio/wav"' || fail "its audio is not labelled: $r"
post /api/choose '{"key": "speech-voice", "value": "my-voice"}' > /dev/null
post /api/say-hello '{}' > /dev/null
wait_for "spoke audio/wav $(printf 'WAVE:low:Good morning.' | base64)" "$work/home/journal.agel"
post /api/choose '{"key": "ext:my-voice", "value": false}' > /dev/null
post /api/say-hello '{}' > /dev/null
wait_for 'Voice provider my-voice is not installed or is off\|Unknown voice: my-voice' "$work/home/journal.agel"
stop
echo "read-aloud: ok"
