#!/bin/sh
# What the model saw, as the original's context extension: a header above
# the first input with the system prompt by section, the tools and their
# token estimates; a prompt change mid-conversation is a marker with a
# diff; the pinned prompt lights up with the changes since the baseline
# and Dismiss makes the current prompt the new one.
#   sh ultimate/tests/context.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/context.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-context.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "context: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { n=0; until grep -q -- "$1" "$2" 2>/dev/null; do n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1'"; sleep 0.05; done; }
mkdir -p "$work/project" "$work/user" "$HOME"
printf '# Rules\n\nAlways answer in English.\n' > "$work/project/AGENTS.md"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4821)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/context/script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
post() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$2" "$url$1"; }
j="$work/home/journal.agel"
expect() { printf '%s' "$1" | grep -c -- "$2" >/dev/null || fail "$3: no '$2'"; }
refute() { if printf '%s' "$1" | grep -c -- "$2" >/dev/null; then fail "$3: '$2' is there"; fi; }

# ---- 1. the start header: sections, tools, tokens
post /api/submit '{"text": "Hello.", "mode": "steer"}'
wait_for 'First answer.' "$j"
page=$(curl -s "$url/?conversation=2")
expect "$page" 'data-context-header="start"' "the start header"
expect "$page" '<span class="section-label">System prompt</span>' "the system prompt part"
expect "$page" '<span class="section-label">Tools</span>' "the tools part"
expect "$page" 'project_instructions · ' "the project instructions section with its path"
expect "$page" '<span class="ctx-name">identity</span>' "the identity section"
expect "$page" '<span class="ctx-name">read</span>' "the read tool"
expect "$page" '≈ [0-9.]*k tokens' "the token estimate"
refute "$page" 'class="ctx-pinned"' "nothing changed yet"
grep -q '^([0-9]* ctx-prompt 2 ' "$j" || fail "the first prompt was not kept"

# ---- 2. a change: a marker with a diff, the pin lights up
printf '# Rules\n\nAlways answer in English.\nKeep it short.\n' > "$work/project/AGENTS.md"
sleep 1
post /api/submit '{"text": "Again.", "mode": "steer"}'
wait_for 'Second answer.' "$j"
grep -q 'ctx-change' "$j" || fail "no change entry"
page=$(curl -s "$url/?conversation=2")
expect "$page" 'class="entry ctx-change"' "the marker"
expect "$page" '1 section changed · +' "the marker's counts"
expect "$page" '<span class="add">+ Keep it short.</span>' "the line diff"
expect "$page" 'class="ctx-pinned"' "the pin lights up"
expect "$page" 'Changed since you last looked' "the changes since the baseline"

# ---- 3. Dismiss: the current prompt is the baseline, the pin goes quiet
post /api/context-dismiss '{"conversation": "2"}'
wait_for 'ctx-seen 2 1' "$j"
page=$(curl -s "$url/?conversation=2")
refute "$page" 'class="ctx-pinned"' "the pin after Dismiss"
expect "$page" 'class="entry ctx-change"' "the marker stays"

# ---- 4. an unchanged prompt keeps no new version
post /api/submit '{"text": "Once more.", "mode": "steer"}'
wait_for 'Third answer.' "$j"
[ "$(grep -c '^([0-9]* ctx-prompt 2 ' "$j")" = 2 ] || fail "an unchanged prompt was kept again"
echo "context: ok"
