#!/bin/sh
# watch_video (the original's) against local fakes of ChatGPT's upload,
# video connector and Codex responses, and of OpenAI's Files API
# (tests/video/fake.py): the clip is uploaded, the frames and sound the model
# asks for come back to it with its own output items unchanged, a first look
# says what it is and stops in time, start and end bound what is read, an API
# key works without a login and its upload is deleted; and only recordings
# and attachments, never a link out of them, are uploaded.
#
#   sh ultimate/tests/video.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/video.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-video.XXXXXX")
pid=""
trap 'st=$?; [ -z "$pid" ] || kill $pid 2>/dev/null || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; exit $st' EXIT
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
unset OPENAI_API_KEY GEMINI_API_KEY 2>/dev/null || true
fail() { cat "$work/out.txt" "$work/log" 2>/dev/null || true; echo "video: FAIL: $*"; exit 1; }
mkdir -p "$work/project" "$work/user" "$HOME" "$PI_CODING_AGENT_DIR"
python3 "$here/video/fake.py" "$work/log" > "$work/port" 2> "$work/fake.err" &
pid=$!
n=0; until [ -s "$work/port" ]; do n=$((n+1)); [ $n -lt 600 ] || fail "no fake service"; sleep 0.05; done
base="http://127.0.0.1:$(cat "$work/port")"
export ULTIMATE_OPENAI_TEST_URL="$base/v1"
printf '{"codexBaseUrl": "%s/chatgpt"}' "$base" > "$work/user/settings.json"
ask() { # home reply...: one turn whose calls are the reply
  h="$work/$1"; shift
  mkdir -p "$h/recordings"; printf 'not really a webm' > "$h/recordings/clip.webm"
  printf '%s' "$*" | sed "s|HOME|$h|g" | python3 -c 'import json,sys; print("(ultimate %s \"Seen.\")" % json.dumps("```call\n" + sys.stdin.read() + "\n```"))' > "$work/script.agel"
  : > "$work/log"
  AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$h" --user-dir "$work/user" \
    --script "$work/script.agel" --input "Watch it." > "$work/out.txt" 2>&1 || fail "the run failed"
}
said() { grep -q -- "$1" "$work/out.txt" || fail "$2: no '$1'"; }
did() { grep -q -- "$1" "$work/log" || fail "$2: no '$1' in the requests"; }

# ---- 1. no login and no key
ask none '(watch_video "HOME/recordings/clip.webm" "Does it flicker?")'
said 'watch_video needs a ChatGPT login (Logins) or an OPENAI_API_KEY' "nothing set up"

# ---- 2. the ChatGPT login: a first look
printf '{"openai-codex": {"type": "oauth", "access": "tok", "refresh": "r", "accountId": "acct", "expires": 9999999999999}}' > "$PI_CODING_AGENT_DIR/auth.json"
ask look '(watch_video "HOME/recordings/clip.webm" "Does it flicker?")'
said 'It flickers at 1.2 s\.' "the answer"
said 'First look: a sparse skim, not a complete viewing; audio sampled\.' "the label"
said 'ChatGPT plan · 2000 in / 100 out · weekly usage: 37% of the limit in total, not this call · [0-9]* s · read 0–9.500 s at 1.500 fps' "the usage line"
did 'files clip.webm 17 codex acct Bearer tok' "the upload is announced"
did 'PUT /blob BlockBlob 17' "the clip's bytes"
did 'question Does it flicker?||Video metadata: {"duration": 3.0, "has_audio": true}' "the question"
did 'respond gpt-6.3-astra low look tools 1' "a first look at low effort"
did '"end": 9.5, "fps": 1.5, "modalities": \["frames", "audio"\], "resolution": 240, "source_ref": "sediment://file_1", "start": 0' "the read"
did '"cursor": "more"' "the second page"
did 'got input_text input_text input_image input_audio input_text input_text input_image$' "the frames and sound"
[ -z "$(ls "$work/look/watch" 2>/dev/null)" ] || fail "request files were left behind"
grep -q 'Bearer tok\|"tok"' "$work/look/journal.agel" "$work/out.txt" && fail "the token leaked"

# ---- 3. closely, between two seconds
ask full '(watch_video "HOME/recordings/clip.webm" "Does it flicker?" full #t start 1 end "2.5")'
did 'respond gpt-6.3-astra medium full tools 1' "full at medium effort"
did 'Only look at seconds 1–2.500 of the clip' "the window in the question"
did '"end": 2.5, .*"start": 1' "the read is bounded"
grep -q 'First look' "$work/out.txt" && fail "a full watch is labelled a first look"
ask window '(watch_video "HOME/recordings/clip.webm" "x" start 3 end 2)'
said 'watch_video needs start before end' "a backwards window"

# ---- 4. a first look that runs out of time fails, and says what it had
ask slow '(watch_video "HOME/recordings/clip.webm" "stall please" timeoutMs 6000)'
said "watch_video's first look ran out of time before it had an answer (0 frames and 0 audio parts received)" "the time limit"

# ---- 5. what may be uploaded
ask outside '(watch_video "HOME/journal.agel" "x")'
said 'Only browser recordings and composer attachments can be watched' "a file outside the folders"
mkdir -p "$work/link/recordings"; echo secret > "$work/secret.webm"; ln -s "$work/secret.webm" "$work/link/recordings/link.webm"
ask link '(watch_video "HOME/recordings/link.webm" "x")'
said 'outside the recordings and attachments folders, so it is not uploaded' "a link out of the folder"
grep -q files "$work/log" && fail "a linked file was uploaded"

# ---- 6. an API key without a login
rm "$PI_CODING_AGENT_DIR/auth.json"; export OPENAI_API_KEY=sk-test
ask api '(watch_video "HOME/recordings/clip.webm" "What is it?" full #t)'
said 'A red square\.' "the API route's answer"
said 'gpt-6.3-astra · 10000 in / 100 out · \$0.084 · [0-9]* s · read 0–2.500 s at 1 fps' "its cost"
did 'api-upload Bearer sk-test True True True' "the form upload"
did 'api-ask gpt-6.3-astra video_read file_9' "the question"
did 'DELETE /v1/files/file_9' "the upload is deleted"
echo "video: ok"
