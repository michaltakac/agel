#!/bin/sh
# Models and fast mode, against the local capture service of images.sh:
#   - fast mode asks for the priority tier on the ChatGPT login and the
#     OpenAI key, for a model in fastModels, a family with fast on and a
#     definition with fast: true, and for nothing else; the popover's switch
#     edits only that list in settings.json; another provider's entry turns
#     it off with a notice;
#   - the picker lists every model with context, thinking and price; a
#     thinking level is brought down to what the model has; a model its
#     provider no longer lists says so and offers another;
#   - attachments over 4 MB come in pieces, and attached audio reaches
#     GPT-6.3 Astra as sound.
#
#   sh ultimate/tests/models.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/models.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-models.XXXXXX")
pid="" fake=""
trap 'st=$?; { [ -z "$pid" ] || kill $pid; [ -z "$fake" ] || kill $fake; wait; } 2>/dev/null || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; exit $st' EXIT
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi" OPENAI_API_KEY=k GROQ_API_KEY=k
fail() { tail -40 "$work/out.txt" 2>/dev/null || true; echo "models: FAIL: $*"; exit 1; }
mkdir -p "$work/project" "$work/user/agents" "$work/got" "$HOME" "$PI_CODING_AGENT_DIR"
python3 "$here/images/fake.py" "$work/got" > "$work/port" 2>/dev/null &
fake=$!
n=0; until [ -s "$work/port" ]; do n=$((n+1)); [ $n -lt 600 ] || fail "no fake service"; sleep 0.05; done
base="http://127.0.0.1:$(cat "$work/port")"
printf '{ "summaryModel": "off", "empty": [], "ratio": 1.50,\n  "piCatalogUrl": "off", "codexBaseUrl": "%s/codex", "providerBaseUrls": {"openai-api": "%s/openai-api", "groq": "%s/groq"},\n  "modelFamilies": {"families": {"swift": {"model": "openai-codex/gpt-6-luna", "fast": true}}} }\n' "$base" "$base" "$base" > "$work/user/settings.json"
printf '{"openai-codex": {"type": "oauth", "access": "t", "refresh": "r", "accountId": "a", "expires": 9999999999999}}' > "$PI_CODING_AGENT_DIR/auth.json"
printf -- '---\nname: quick\ndescription: Quick.\nmodel: openai-codex/gpt-6-sol\nfast: true\ntools: [read]\n---\nAnswer.\n' > "$work/user/agents/quick.md"
printf -- '---\nname: calm\ndescription: Calm.\nmodel: openai-codex/gpt-6-sol\ntools: [read]\n---\nAnswer.\n' > "$work/user/agents/calm.md"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --provider codex --model gpt-6.1-sol > "$work/out.txt" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n+1)); [ $n -lt 1200 ] || fail "server did not start"; sleep 0.1; done
curl -s -N --max-time 3000 "$url/events?conversation=2" > "$work/events" &
stream=$!
j="$work/home/journal.agel"
wait_for() { n=0; until grep -q -- "$1" "$2" 2>/dev/null; do n=$((n+1)); [ $n -lt 1800 ] || fail "timed out waiting for '$1'"; sleep 0.1; done; }
wait_for 'event: hello' "$work/events"
sid=$(grep -A1 'event: hello' "$work/events" | sed -n 's/^data: //p' | head -1)
post() { body=$2; curl -s --max-time 60 -H 'Content-Type: application/json' -d "{\"stream\": $sid, ${body#\{}" "$url$1"; }
model() { post /api/set-model "{\"conversation\": 2, \"model\": \"$1\", \"effort\": \"*\"}"; }
turn() { before=$(grep -c 'assistant "Done\.' "$j" || true); post /api/submit "{\"conversation\": 2, \"text\": \"$1\"}"; n=0; until [ "$(grep -c 'assistant "Done\.' "$j" || true)" -gt "$before" ]; do n=$((n+1)); [ $n -lt 1800 ] || fail "no answer to '$1'"; sleep 0.1; done; }
last() { ls "$work/got" | sed -n "s/^$1-\([0-9]*\)\.json\$/\1/p" | sort -n | tail -1; }
tier() { grep -q '"service_tier":"priority"' "$work/got/$1-$(last "$1").json"; }

# ---- 1. fast mode
turn "One."
tier codex && fail "fast without being asked"
post /api/dialog '{"name": "model"}'
wait_for 'aria-label="Fast mode" aria-checked="false"' "$work/events"
cp "$work/user/settings.json" "$work/before"
post /api/fast-set '{"model": "openai-codex/gpt-6.1-sol", "on": "yes"}'
wait_for 'aria-label="Fast mode" aria-checked="true"' "$work/events"
turn "Two."
tier codex || fail "the listed model is not fast on the ChatGPT login"
post /api/fast-set '{"model": "openai-codex/gpt-6.1-sol", "on": "no"}'
sed 's/"fastModels": \[\], //' "$work/user/settings.json" | cmp -s - "$work/before" || fail "the switch changed more of settings.json than its list"
turn "Three."
tier codex && fail "still fast after the switch went off"
post /api/fast-set '{"model": "openai/gpt-6.2-sol", "on": "yes"}'
model openai-api/gpt-6.2-sol
turn "Four."
tier openai-api || fail "the API key's model is not fast"
model groq/openai/gpt-oss-120b
post /api/dialog '{"name": "model"}'
turn "Five."
tier groq && fail "a provider without the tier was asked for it"
post /api/set-model '{"conversation": 2, "family": "swift", "model": "*", "effort": "*"}'
turn "Six."
tier codex || fail "a fast family is not fast"
grep -q '"model":"gpt-6-luna"' "$work/got/codex-$(last codex).json" || fail "the family's model did not run"
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/sub" --user-dir "$work/user" --script "$here/models/script.agel" --input "Go." > "$work/sub.txt" 2>&1 || fail "the subagent run failed"
quick=$(grep -l '"service_tier":"priority"' "$work"/got/codex-*.json | xargs grep -l 'gpt-6-sol"' | wc -l | tr -d ' ')
[ "$quick" -ge 1 ] || fail "a definition with fast: true is not fast"
[ "$(grep -l '"model":"gpt-6-sol"' "$work"/got/codex-*.json | wc -l | tr -d ' ')" -gt "$quick" ] || fail "a definition without it is fast too"
printf '{"fastModels": ["groq/llama"], "codexBaseUrl": "%s/codex"}' "$base" > "$work/bad-user.json"
mkdir -p "$work/bad"; cp "$work/bad-user.json" "$work/bad/settings.json"
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/bad-home" --user-dir "$work/bad" --provider codex --model gpt-6.1-sol --input "Go." > "$work/sub.txt" 2>&1 || fail "the run with a bad list failed"
grep -q 'Invalid fastModels.*groq/llama.*fast mode is off' "$work/bad-home/journal.agel" || fail "no notice about a bad entry"

# ---- 2. thinking levels, the picker, a model that is gone
model openai-api/gpt-6.2-sol
post /api/set-effort '{"conversation": 2, "effort": "max"}'
turn "Seven."
grep -q '"reasoning":{"effort":"high"}' "$work/got/openai-api-$(last openai-api).json" || fail "max was not brought down to high"
for i in 1 2 3; do post /api/cycle-effort '{}'; done
wait_for 'choose "effort:2" "high"' "$j"
grep -q 'choose "effort:2" "xhigh"' "$j" && fail "Shift+Tab offered a level the model does not have"
post /api/dialog '{"name": "model-other"}'
wait_for 'data-filter="#model-list"' "$work/events"
wait_for 'GPT-6.1 Sol.*1.0M · thinks · $2 / $10' "$work/events"
model groq/gone-model-7b
wait_for 'groq/gone-model-7b no longer exists. Pick a model.' "$work/events"
wait_for 'data-arg-model="groq/[^"]*">→ ' "$work/events"

# ---- 3. attachments in pieces, and audio
model codex/gpt-6.3-astra
python3 "$here/models/upload.py" "$url" "$work/home" || fail "uploads in pieces"
printf 'RIFFsound' > "$work/clip.wav"
line=$(curl -s -H 'Content-Type: application/json' -d "{\"name\": \"clip.wav\", \"type\": \"audio/wav\", \"data\": \"$(base64 < "$work/clip.wav")\"}" "$url/api/attach" | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["line"]))')
before=$(grep -c 'assistant "Done\.' "$j"); post /api/submit "{\"conversation\": 2, \"text\": \"Listen.\", \"attachments\": $line}"
n=0; until [ "$(grep -c 'assistant "Done\.' "$j")" -gt "$before" ]; do n=$((n+1)); [ $n -lt 1800 ] || fail "no answer about the audio"; sleep 0.1; done
grep -q "clip.wav.*{\"type\":\"input_audio\",\"audio_url\":\"data:audio/wav;base64,$(base64 < "$work/clip.wav")\"}" "$work/got/codex-$(last codex).json" ||
  grep -q "{\"audio_url\":\"data:audio/wav;base64,$(base64 < "$work/clip.wav")\",\"type\":\"input_audio\"}" "$work/got/codex-$(last codex).json" || fail "the audio is not in the request"
grep -q 'base64,' "$j" && fail "the audio reached the journal"
model codex/gpt-6.1-sol
turn "Eight."
grep -q input_audio "$work/got/codex-$(last codex).json" && fail "a model that hears nothing was sent audio"
kill $stream 2>/dev/null || true
echo "models: ok"
