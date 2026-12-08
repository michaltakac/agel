#!/bin/sh
# The extensions over HTTP, with curl as the browser.
#   1. Scripted provider: every panel, dialog and surface renders without an
#      extension error; status, manifest, share, attachments, secrets,
#      shortcuts, the model picker, pause and play; a hands-off goal whose
#      turns call an MCP server (written in Agel), draw a mermaid diagram and
#      start a background test run.
#   2. The anthropic provider against a local Messages-API endpoint (Agel):
#      streamed replies, usage and cost, and model-written compaction.
#
#   sh ultimate/tests/ext.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/ext.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-ext.XXXXXX")
pids=""
cleanup() {
  for p in $pids; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done || true
  [ -n "${KEEP:-}" ] || rm -rf "$work"
}
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$work/project" "$work/user"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
  git -c user.name=Agel -c user.email=agel@example.invalid commit -qm init)

fail() { echo "ext: FAIL: $*"; for f in "$work"/*.out; do echo "--- $f"; tail -40 "$f"; done; exit 1; }
expect() { printf '%s' "$1" | grep -q -- "$2" || fail "$3: no '$2'"; }
wait_for() {
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 300 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
start_server() { # name, then ultimate args
  name=$1; shift
  AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "$work/project" \
    --home "$work/$name-home" --user-dir "$work/user" "$@" > "$work/$name.out" 2>&1 &
  pids="$pids $!"
  n=0
  until grep -q '^Ultimate: http' "$work/$name.out" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 100 ] || fail "$name did not start"; sleep 0.1
  done
  url=$(sed -n 's/^Ultimate: //p' "$work/$name.out" | head -1)
}
open_stream() { # file
  curl -s -N --max-time 60 "$url/events" > "$1" &
  pids="$pids $!"
  wait_for 'event: hello' "$1"
  sid=$(grep -m1 -A1 'event: hello' "$1" | sed -n 's/^data: //p')
}
post() { # path json
  body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/")
  code=$(curl -s --max-time 10 -o "$work/last-post" -w '%{http_code}' -H 'Content-Type: application/json' -d "$body" "$url$1")
  case "$code" in 2*) ;; *) fail "POST $1 answered $code: $(cat "$work/last-post")" ;; esac
}

# MCP server command: the host binary, then its arguments.
set -- $host
mcp_cmd=$1; shift
mcp_args=""
for a in "$@" "$root/ultimate/prelude.agel" "$root/ultimate/json.agel" "$here/ext/mcp-server.agel"; do
  mcp_args="$mcp_args${mcp_args:+, }\"$a\""
done
printf '{"mcpServers": {"echo": {"command": "%s", "args": [%s]}}, "fastModels": ["claude-opus-5-5"]}' "$mcp_cmd" "$mcp_args" > "$work/user/settings.json"

# ---- 1. scripted
start_server one --provider scripted --script "$here/ext/script.agel"
open_stream "$work/one.events"
for t in extensions info tasks secrets instances; do post /api/panel "{\"tab\": \"$t\"}"; done
for d in model goal context setup shortcuts projects; do post /api/dialog "{\"name\": \"$d\"}"; done
post /api/dialog '{"name": ""}'
post /api/view '{"surface": "reel"}'
post /api/view '{"surface": "agent", "conversation": "2"}'
sleep 0.5
grep -q 'extension render\|extension hook' "$work/one.out" && fail "an extension failed to render"
wait_for 'class="ext-row"' "$work/one.events"
wait_for '<dl class="info">' "$work/one.events"
wait_for 'shortcut-list' "$work/one.events"
wait_for 'context-pre' "$work/one.events"

status=$(curl -s "$url/api/status")
expect "$status" '"provider":"scripted"' "status"
expect "$(curl -s "$url/manifest.webmanifest")" 'share_target' "manifest"
expect "$(curl -s "$url/ext.js")" "Ultimate.on('sound'" "ext.js"
expect "$(curl -s "$url/ext.css")" '.ext-row' "ext.css"

post /api/attach '{"name": "note.txt", "data": "aGVsbG8gZnJvbSB0aGUgcGFnZQ=="}'
path=$(sed -n 's/.*"path": *"\([^"]*\)".*/\1/p' "$work/last-post")
[ "$(cat "$work/project/$path")" = "hello from the page" ] || fail "attachment ($path)"

post /api/secret-set '{"name": "EXT_TEST_SECRET", "value": "s3cret-value"}'
grep -q s3cret-value "$work/user/secrets.json" || fail "secret not saved"
grep -q s3cret-value "$work/one-home/journal.agel" && fail "a secret reached the journal"
case "$(ls -l "$work/user/secrets.json")" in -rw-------*) ;; *) fail "secrets.json is not mode 600" ;; esac

post /api/shortcuts-save '{"post:/api/pause": "mod+shift+y"}'
grep -q 'mod+shift+y' "$work/one-home/journal.agel" || fail "shortcut not kept"
post /api/set-model '{"conversation": "2", "model": "sonnet", "effort": "high"}'
grep -q '"model:2" "sonnet"' "$work/one-home/journal.agel" || fail "model choice not kept"

# Pause holds new work; play releases it.
post /api/pause '{}'
expect "$(curl -s "$url/api/status")" '"paused":true' "paused"
post /api/goal-start '{"text": "Check the echo MCP server"}'
sleep 1
grep -q 'Use the echo server' "$work/one-home/journal.agel" && fail "work ran while paused"
post /api/pause '{}'
wait_for 'three two one' "$work/one-home/journal.agel"
wait_for 'Use the echo server for the check' "$work/one-home/journal.agel"
wait_for '┌' "$work/one.events"
wait_for 'goal-end' "$work/one-home/journal.agel"
wait_for 'test run 1 passed' "$work/one-home/journal.agel"
wait_for 'Plain answer' "$work/one-home/journal.agel"
git -C "$work/project" log -1 --format=%B | grep -q 'Ultimate-Conversation: 2' || fail "no commit trailer"
expect "$(curl -s "$url/api/status")" '"goal":null' "goal closed"
grep -q 'extension render\|extension hook' "$work/one.out" && fail "an extension failed: $(grep extension "$work/one.out" | head -3)"

# ---- 2. anthropic provider, compaction
$host "$root/ultimate/prelude.agel" "$root/ultimate/json.agel" "$root/ultimate/http.agel" "$root/bench/model-endpoint.agel" -- 0 text > "$work/endpoint.out" 2>&1 &
pids="$pids $!"
wait_for '^endpoint: ' "$work/endpoint.out"
base=$(sed -n 's|^endpoint: \(http://[^/]*\)/v1|\1|p' "$work/endpoint.out")
printf '{"anthropicBaseUrl": "%s", "transcriptBytes": 1200}' "$base" > "$work/user/settings.json"
ANTHROPIC_API_KEY=test start_server two --provider anthropic
open_stream "$work/two.events"
for i in 1 2 3 4 5 6; do
  post /api/submit "{\"text\": \"Message $i: $(printf 'x%.0s' $(seq 1 300))\", \"mode\": \"steer\"}"
  n=0; until [ "$(grep -c 'Done\.' "$work/two-home/journal.agel")" -ge "$i" ]; do n=$((n+1)); [ $n -lt 200 ] || fail "anthropic turn $i"; sleep 0.05; done
done
grep -q ' usage 2 ' "$work/two-home/journal.agel" || fail "no usage records"
wait_for "compaction 2" "$work/two-home/journal.agel"
wait_for "Compacted: the entries" "$work/two-home/journal.agel"
echo "ext: ok ($(grep -c 'event: patch' "$work/one.events") + $(grep -c 'event: patch' "$work/two.events") patches)"
