#!/bin/sh
# Images reach the model as image blocks, checked in the request bodies
# local fakes received (tests/images/), byte for byte:
#   - an image attached by the user and one a tool returned (read), on each
#     provider's API: Claude Code (native tools and call blocks), the Claude
#     API, chat completions (local endpoint, Copilot, Groq), OpenAI
#     responses (API key and Codex login), Gemini, Bedrock, and a
#     text-only model, which gets a note instead;
#   - forwarded with subagent and message, from an MCP tool's result, with
#     the refusals; an image over 1600 px is shrunk with a note.
#
#   sh ultimate/tests/images.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/images.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-images.XXXXXX")
work=$(cd "$work" && pwd -P)
pid=
trap 'st=$?; [ -z "$pid" ] || { kill $pid; wait $pid; } 2>/dev/null || true; pkill -f "$work/" 2>/dev/null || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; exit $st' EXIT
export ULTIMATE_TODAY=2026-01-01 HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi" FAKE_CLAUDE_LOG="$work/claude.log"
unset AWS_BEARER_TOKEN_BEDROCK AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY 2>/dev/null || true
export PATH="$here/images:$PATH"
fail() { cat "$work/out.txt" 2>/dev/null || true; echo "images: FAIL: $*"; exit 1; }
mkdir -p "$work/project" "$work/user/agents" "$work/got" "$HOME" "$PI_CODING_AGENT_DIR"
png() { python3 "$here/images/png.py" "$@"; }
png "$work/project/pic.png" 40 30 200 30 30
png "$work/user.png" 50 20 30 30 200
png "$work/project/big.png" 3200 1000 10 200 10
echo "not a picture" > "$work/project/notes.png"

python3 "$here/images/fake.py" "$work/got" > "$work/port" 2> "$work/fake.err" &
pid=$!
n=0; until [ -s "$work/port" ]; do n=$((n+1)); [ $n -lt 600 ] || fail "no fake service"; sleep 0.05; done
base="http://127.0.0.1:$(cat "$work/port")"
printf '{"anthropicBaseUrl": "%s/anthropic", "codexBaseUrl": "%s/codex", "copilotBaseUrl": "%s/copilot", "bedrockBaseUrl": "%s/bedrock", "providerBaseUrls": {"groq": "%s/groq", "openai-api": "%s/openai-api", "google": "%s/google"}}' \
  "$base" "$base" "$base" "$base" "$base" "$base" "$base" > "$work/user/settings.json"
printf '{"openai-codex": {"type": "oauth", "access": "t", "refresh": "r", "accountId": "a", "expires": 9999999999999}, "github-copilot": {"type": "oauth", "access": "t", "refresh": "r", "expires": 9999999999999}}' > "$PI_CODING_AGENT_DIR/auth.json"

message() { # home -> the composer's message for user.png
  mkdir -p "$1/attachments/1"; cp "$work/user.png" "$1/attachments/1/user.png"
  printf 'What is this?\n\nAttached image: `user.png` (1 KB, image/png) at `%s/attachments/1/user.png`' "$1"
}

# ONLY=forward skips the providers
if [ "${ONLY:-all}" = all ]; then
# ---- 1. every API: the attached image in the first request, both in the second
ask() { # name model [ENV...]
  name=$1 model=$2; shift 2
  text=$(message "$work/$name-home")
  env "$@" AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/$name-home" --user-dir "$work/user" \
    --model "$model" --input "$text" > "$work/out.txt" 2>&1 || fail "$name: the run failed"
  grep -q 'assistant "Done\.' "$work/$name-home/journal.agel" || fail "$name: no answer"
}
both() { # name api
  python3 "$here/images/check.py" "$work/got/$1-1.json" "$2" "$work/user.png" || fail "$1, the user's image"
  python3 "$here/images/check.py" "$work/got/$1-2.json" "$2" "$work/user.png" "$work/project/pic.png" || fail "$1, the tool's image"
}
ask anthropic anthropic/claude-opus-5-5 ANTHROPIC_API_KEY=k;            both anthropic anthropic
grep -q '"cache_control"' "$work/got/anthropic-2.json" || fail "the prompt lost its cache breakpoint"
ask openai openai/local ULTIMATE_OPENAI_BASE_URL="$base/openai/v1";     both openai chat
ask copilot copilot/claude-opus-5.5;                                    both copilot chat
grep -qi '^copilot-vision-request: true' "$work/got/copilot-1.headers" || fail "Copilot's vision header"
ask groq groq/meta-llama/llama-4-scout-17b-16e-instruct GROQ_API_KEY=k; both groq chat
ask codex codex/gpt-6.1-sol;                                            both codex responses
ask openai-api openai-api/gpt-6.1-sol OPENAI_API_KEY=k;                 both openai-api responses
ask google google/gemini-3.5-flash GEMINI_API_KEY=k;                    both google gemini
ask bedrock bedrock/global.anthropic.claude-opus-5-5 AWS_BEARER_TOKEN_BEDROCK=k; both bedrock bedrock

# a text-only model: no image block, a note in its place
rm -f "$work/got"/groq-*
kill $pid; wait $pid 2>/dev/null || true
: > "$work/port"
python3 "$here/images/fake.py" "$work/got" > "$work/port" 2> "$work/fake.err" &
pid=$!
n=0; until [ -s "$work/port" ]; do n=$((n+1)); [ $n -lt 600 ] || fail "no fake service"; sleep 0.05; done
base="http://127.0.0.1:$(cat "$work/port")"
printf '{"providerBaseUrls": {"groq": "%s/groq"}}' "$base" > "$work/user/settings.json"
ask blind groq/openai/gpt-oss-120b GROQ_API_KEY=k
python3 "$here/images/check.py" "$work/got/groq-2.json" chat || fail "a text-only model was sent an image"
grep -q 'image omitted: this model does not read images' "$work/got/groq-2.json" || fail "a text-only model was not told"

# ---- 2. Claude Code: native tools, then call blocks
ask native claude-code/opus
grep '"type":"user"' "$work/claude.log" > "$work/native-user" || fail "no user message"
python3 "$here/images/check.py" "$work/native-user" anthropic "$work/user.png" || fail "native, the user's image"
grep '"request_id":"call-1"' "$work/claude.log" > "$work/native-tool" || fail "no tool result"
python3 "$here/images/check.py" "$work/native-tool" mcp "$work/project/pic.png" || fail "native, the tool's image"
rm -f "$work/claude.log"
printf '{"claudeNativeTools": false}' > "$work/user/settings.json"
ask blocks claude-code/opus
grep '"type":"user"' "$work/claude.log" | sed -n 1p > "$work/blocks-1"; grep '"type":"user"' "$work/claude.log" | sed -n 2p > "$work/blocks-2"
python3 "$here/images/check.py" "$work/blocks-1" anthropic "$work/user.png" || fail "call blocks, the user's image"
python3 "$here/images/check.py" "$work/blocks-2" anthropic "$work/project/pic.png" || fail "call blocks, the tool's image"

fi
# ---- 3. in the web server: the composer's upload, MCP images, forwarding,
# refusals, shrinking, and the picture on the page (scripted)
printf -- '---\nname: looker\ndescription: Looks.\ntools: [read]\n---\nLook.\n' > "$work/user/agents/looker.md"
printf -- '---\nname: blind\ndescription: Cannot see.\nmodel: scripted/gpt-oss-20b\ntools: [read]\n---\nLook.\n' > "$work/user/agents/blind.md"
printf '{"mcpServers": {"eye": {"command": "python3", "args": ["%s", "%s"]}}}' "$here/images/mcp-image.py" "$work/project/pic.png" > "$work/user/settings.json"
[ -z "$pid" ] || { kill $pid; wait $pid; } 2>/dev/null || true
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" --home "$work/web" --user-dir "$work/user" \
  --provider scripted --script "$here/images/script.agel" > "$work/out.txt" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n+1)); [ $n -lt 1200 ] || fail "server did not start"; sleep 0.1; done
n=0; until curl -s "$url/?conversation=2" | grep -q '>MCP 1/1<'; do n=$((n+1)); [ $n -lt 600 ] || fail "the MCP server did not connect"; sleep 0.2; done
json() { curl -s --max-time 60 -H 'Content-Type: application/json' -d "$2" "$url$1"; }
answer=$(json /api/attach "{\"name\": \"us/er\`.png\", \"type\": \"image/png\", \"data\": \"$(base64 < "$work/user.png" | tr -d '\n')\"}")
line=$(printf '%s' "$answer" | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["line"]))')
case "$line" in *'Attached image: `er.png` ('*' B, image/png) at `'"$work/web/attachments/"*) ;; *) fail "the upload answered $answer" ;; esac
json /api/submit "{\"conversation\": 2, \"text\": \"What is this?\", \"attachments\": $line}"
j="$work/web/journal.agel"
n=0; until grep -q 'saw Multiply coordinates by 2.00: ' "$j" && [ "$(grep -c 'saw /images/: ' "$j")" -ge 3 ]; do n=$((n+1)); [ $n -lt 1800 ] || fail "the scripted run did not finish"; sleep 0.1; done
grep -q 'saw /images/: no' "$j" && fail "a child did not get its image"
name_of() { ls "$work/web/images" | grep -- "-$1\.[a-z]*\$" | head -1; }
user=$(name_of 50x20) pic=$(name_of 40x30) big=$(name_of 1600x500)
grep -q " 2 user \"What is this?.*(\"$user\"))" "$j" || fail "the user's image is not on the input"
grep -q " 3 user .*(\"$user\"))" "$j" || fail "the first child's image is not the user's"
grep -q " 4 user .*(\"$pic\"))" "$j" || fail "the MCP image did not go along with subagent"
grep -q " 3 user \"Look again.\".*(\"$pic\"))" "$j" || fail "the MCP image did not go along with message"
grep -q '"mcp" "Here it is." #f ("'"$pic"'")' "$j" || fail "the MCP image is not on its result"
grep -q 'images: entry 99999 is not in this conversation' "$j" || fail "an unknown entry was not refused"
grep -q 'images: scripted/gpt-oss-20b reads no images; start the subagent on a model that does' "$j" || fail "a blind child was not refused"
grep -q 'notes.png: not a PNG, JPEG, GIF or WebP image' "$j" || fail "a file that is no image"
grep -q 'original 3200x1000, displayed at 1600x500' "$j" || fail "a large image was not shrunk with a note"
grep -q 'saw Multiply coordinates by 2.00: yes' "$j" || fail "the note did not reach the model"
curl -s "$url/?conversation=2" > "$work/page"
for f in "$user" "$pic" "$big"; do grep -q "src=\"/api/image?f=$f\"" "$work/page" || fail "$f is not on the page"; done
grep -q 'What is this?<span class="file-chips">' "$work/page" || fail "the attachment is not a chip"
curl -s "$url/api/image?f=$user" | grep -q "width=\"50\" height=\"20\".*data:image/png;base64,$(base64 < "$work/user.png" | tr -d '\n' | cut -c1-60)" || fail "the page's image"
[ "$(curl -s -o /dev/null -w '%{http_code}' "$url/api/image?f=../journal-1x1.png")" = 404 ] || fail "a path outside the images folder"
# over 8 MB is refused; folders older than 30 days go when the harness opens
{ printf '{"name": "large.bin", "data": "'; head -c 11200000 /dev/zero | tr '\0' 'A'; printf '"}'; } > "$work/large.json"
curl -s --max-time 120 -H 'Content-Type: application/json' --data-binary "@$work/large.json" "$url/api/attach" | grep -q 'Files up to 8 MB attach' || fail "a file over 8 MB was taken"
kill $pid; wait $pid 2>/dev/null || true; pid=
mkdir -p "$work/web/attachments/1000000000000-old" "$work/web/attachments/$(date +%s)000-new"
AGEL_HOST="$host" "$root/ultimate/ultimate" replay --project "$work/project" --home "$work/web" --user-dir "$work/user" > /dev/null 2>&1 || true
[ ! -e "$work/web/attachments/1000000000000-old" ] || fail "an attachment older than 30 days was kept"
ls "$work/web/attachments" | grep -q -- '-new$' || fail "a new attachment was removed"
echo "images: ok"
