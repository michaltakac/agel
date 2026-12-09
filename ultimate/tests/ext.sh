#!/bin/sh
# The extensions over HTTP, with curl as the browser.
#   1. Scripted provider: every panel, dialog and surface renders without an
#      extension error; status, manifest, share, attachments, secrets,
#      shortcuts, the model picker, pause and play; a hands-off goal whose
#      turns call an MCP server (written in Agel), draw a mermaid diagram and
#      start a background test run.
#   2. The anthropic provider against a local Messages-API endpoint (Agel):
#      streamed replies, usage and cost, and model-written compaction.
#   3. Subscriptions against the same endpoint standing in for ChatGPT and
#      GitHub: both device-code logins (written to Pi's auth.json), a turn
#      on each, the ChatGPT usage reading in the limits chip, log out;
#      classify from codemode and the Jev phase while a call runs.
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
  pkill -f "$work/" 2>/dev/null || true   # Chrome, ACP and MCP processes the servers started
  n=0; while pgrep -f "$work/" >/dev/null 2>&1 && [ $n -lt 50 ]; do n=$((n+1)); sleep 0.1; done
  pkill -9 -f "$work/" 2>/dev/null || true
  [ -n "${KEEP:-}" ] || rm -rf "$work" 2>/dev/null || { sleep 1; rm -rf "$work"; } || true
}
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
# Never the real logins: Claude Code's, the Codex CLI's and Pi's stay out.
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && printf 'echo suite-passed\n' > suite-test.sh && git add -A &&
  git -c user.name=Agel -c user.email=agel@example.invalid commit -qm init)

fail() { echo "ext: FAIL: $*"; for f in "$work"/*.out; do echo "--- $f"; tail -40 "$f"; done; exit 1; }
expect() { printf '%s' "$1" | grep -q -- "$2" || fail "$3: no '$2'"; }
wait_for() {
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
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
  # long enough for a slow runner to get through every step on one stream
  curl -s -N --max-time 300 "$url/events" > "$1" &
  pids="$pids $!"
  wait_for 'event: hello' "$1"
  sid=$(grep -m1 -A1 'event: hello' "$1" | sed -n 's/^data: //p')
}
# As a Tailscale user on a phone (tailscale serve adds the identity headers).
post_as() { # path json
  body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\", \"tz\": \"Europe\/Vienna\"}/")
  code=$(curl -s --max-time 10 -o "$work/last-post" -w '%{http_code}' -H 'Content-Type: application/json' \
    -H 'Tailscale-User-Login: ada@example.com' -H 'Tailscale-User-Name: Ada Lovelace' \
    -H 'User-Agent: Mozilla/5.0 (iPhone; CPU iPhone OS 19_0 like Mac OS X) AppleWebKit/605.1.15 Version/19.0 Mobile/15E148 Safari/604.1' \
    -d "$body" "$url$1")
  case "$code" in 2*) ;; *) fail "POST $1 as Ada answered $code: $(cat "$work/last-post")" ;; esac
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
acp_args=""
for a in "$@" "$root/ultimate/prelude.agel" "$root/ultimate/json.agel" "$here/ext/acp-agent.agel"; do
  acp_args="$acp_args${acp_args:+, }\"$a\""
done
printf '{"mcpServers": {"echo": {"command": "%s", "args": [%s]}}, "acpAgents": {"fake": {"command": "%s", "args": [%s], "label": "Fake ACP"}}, "fastModels": ["claude-opus-5-5"]}' "$mcp_cmd" "$mcp_args" "$mcp_cmd" "$acp_args" > "$work/user/settings.json"

# ---- 1. scripted
start_server one --provider scripted --script "$here/ext/script.agel"
open_stream "$work/one.events"
for t in extensions info tasks secrets instances; do post /api/panel "{\"tab\": \"$t\"}"; done
for d in model goal context setup shortcuts projects; do post /api/dialog "{\"name\": \"$d\"}"; done
post /api/dialog '{"name": ""}'
post /api/view '{"surface": "inbox"}'
# reel: a stored frame comes back as a data URI; anything outside the screenshots folder does not
mkdir -p "$work/one-home/screenshots"
printf '\211PNG\r\n\032\n' > "$work/one-home/screenshots/c2-1.png"
frame=$(curl -s -H 'Content-Type: application/json' -d '{"f": "c2-1.png"}' "$url/api/reel-frame")
expect "$frame" '"src":"data:image/png;base64,iVBORw0KGgo' "reel frame"
code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"f": "../user/settings.json"}' "$url/api/reel-frame")
[ "$code" = 404 ] || fail "reel frame outside the screenshots folder answered $code"
expect "$(curl -s "$url/reel.js")" 'data-reel-chip' "reel player script"
code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d '{"conversation": 9999}' "$url/api/reel-branch")
[ "$code" = 404 ] || fail "the reel of a missing branch answered $code"
expect "$(curl -s -H 'Content-Type: application/json' -d '{"conversation": 2}' "$url/api/reel-branch")" '"earlier":0' "branch reel"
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

# documents and the UI change log
post /api/panel '{"tab": "documents"}'
wait_for 'class="doc"' "$work/one.events"
post /api/view '{"surface": "system"}'
wait_for 'class="ui-log"' "$work/one.events"
wait_for 'model:2' "$work/one.events"
grep -q 'ui-changed .*"model:2" nil "sonnet" "this machine' "$work/one-home/journal.agel" || fail "no UI change record for the model"

# viewers: Ada's place is hers; a new page of hers opens there, others' do not
post_as /api/view '{"surface": "memory"}'
curl -s -H 'Tailscale-User-Login: ada@example.com' "$url/" | grep -q 'data-lineage-memory-surface' || fail "Ada's new page did not open on her surface"
curl -s "$url/" | grep -q 'data-lineage-memory-surface' && fail "someone else's page opened on Ada's surface"
post /api/view '{"surface": "agent", "conversation": "2"}'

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
wait_for 'Test run 1 passed' "$work/one-home/journal.agel"
wait_for 'Committed.' "$work/one-home/journal.agel"
# sender: who wrote each message, for the model
post_as /api/submit '{"text": "Hi from my phone", "mode": "steer"}'
wait_for 'Sender: Ada Lovelace <ada@example.com> · phone safari on ios · ' "$work/one-home/journal.agel"
grep -q 'Hi from my phone' "$work/one-home/journal.agel" || fail "no phone message"
grep 'Sender: Ada' "$work/one-home/journal.agel" | grep -q 'Europe/Vienna' || fail "no local time zone in the sender line"
grep -q 'Sender: this machine' "$work/one-home/journal.agel" || fail "no sender line for this machine's browser"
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

# ---- 3. subscriptions: logins, providers, limits
printf '{"codexBaseUrl": "%s/backend-api", "openaiAuthUrl": "%s", "githubUrl": "%s", "githubApiUrl": "%s", "copilotBaseUrl": "%s", "typesafeBaseUrl": "%s/v1", "acpAgents": {"fake": {"command": "%s", "args": [%s], "label": "Fake ACP"}}}' \
  "$base" "$base" "$base" "$base" "$base" "$base" "$mcp_cmd" "$acp_args" > "$work/user/settings.json"
start_server three --provider scripted --script "$here/ext/script3.agel"
open_stream "$work/three.events"
post /api/dialog '{"name": "logins"}'
wait_for 'GitHub Copilot subscription' "$work/three.events"
post /api/login '{"provider": "codex"}'
wait_for 'ABCD-1234' "$work/three.events"
wait_for '"openai-codex"' "$work/pi/auth.json"
grep -q 'acct_test' "$work/pi/auth.json" || fail "no ChatGPT account id"
post /api/login '{"provider": "copilot"}'
wait_for 'WXYZ-9876' "$work/three.events"
wait_for '"github-copilot"' "$work/pi/auth.json"
n=0; until case "$(ls -l "$work/pi/auth.json")" in -rw-------*) true ;; *) false ;; esac; do n=$((n+1)); [ $n -lt 100 ] || fail "auth.json is not mode 600"; sleep 0.05; done
# An API key from the Logins dialog lands in Pi's auth.json and lists the provider's models
post /api/key-login '{"provider": "groq", "key": "gsk-test"}'
wait_for '"groq":{"type":"api_key","key":"gsk-test"}' "$work/pi/auth.json"
wait_for 'Key saved (shared with Pi)' "$work/three.events"
post /api/dialog '{"name": "model-other"}'
wait_for 'GPT OSS 120B' "$work/three.events"
post /api/key-logout '{"provider": "groq"}'
n=0; while grep -q '"groq"' "$work/pi/auth.json"; do n=$((n+1)); [ $n -lt 100 ] || fail "the key was not removed"; sleep 0.05; done
post /api/dialog '{"name": "logins"}'
# A provider that needs more than a key asks for it, keeps what was saved, and stores it as Pi does
post /api/key-login '{"provider": "cloudflare-ai-gateway", "key": "cf-key", "var:CLOUDFLARE_ACCOUNT_ID": "acct"}'
wait_for 'Key set; add CLOUDFLARE_GATEWAY_ID' "$work/three.events"
post /api/key-login '{"provider": "cloudflare-ai-gateway", "key": "", "var:CLOUDFLARE_GATEWAY_ID": "gw"}'
wait_for '"cloudflare-ai-gateway":{"type":"api_key","key":"cf-key","env":{"CLOUDFLARE_ACCOUNT_ID":"acct","CLOUDFLARE_GATEWAY_ID":"gw"}}' "$work/pi/auth.json"
post /api/key-logout '{"provider": "cloudflare-ai-gateway"}'
post /api/set-model '{"conversation": "2", "model": "codex/gpt-6-luna", "effort": "*"}'
post /api/submit '{"text": "Hello on ChatGPT", "mode": "steer"}'
wait_for 'Done\.' "$work/three-home/journal.agel"
grep -q ' usage 2 20 2 100 ' "$work/three-home/journal.agel" || fail "no ChatGPT usage ($(grep usage "$work/three-home/journal.agel"))"
wait_for 'limits "chatgpt"' "$work/three-home/journal.agel"
wait_for '>42%<' "$work/three.events"
post /api/set-model '{"conversation": "2", "model": "copilot/claude-sonnet-5.5", "effort": "*"}'
post /api/submit '{"text": "Hello on Copilot", "mode": "steer"}'
n=0; until [ "$(grep -c 'Done\.' "$work/three-home/journal.agel")" -ge 2 ]; do n=$((n+1)); [ $n -lt 200 ] || fail "copilot turn"; sleep 0.05; done
# classify (Jev) from codemode, and the phase classifier on the slow call
post /api/choose '{"key": "ext:classify", "value": true}'
post /api/secret-set '{"name": "TYPESAFE_API_KEY", "value": "ts-test"}'
post /api/set-model '{"conversation": "2", "model": "scripted/", "effort": "*"}'
post /api/submit '{"text": "Classify this", "mode": "steer"}'
wait_for 'codemode → 0.8' "$work/three.out"
wait_for 'verifying' "$work/three.events"
wait_for 'Classified' "$work/three-home/journal.agel"
# page-agent: the ui tool asks the open page; the page (curl here) answers
post /api/choose '{"key": "ext:page-agent", "value": true}'
post /api/set-model '{"conversation": "2", "model": "scripted/", "effort": "*"}'
post /api/submit '{"text": "Drive my page", "mode": "steer"}'
wait_for 'ui-request' "$work/three.events"
uid=$(grep -A1 'ui-request' "$work/three.events" | grep -o '"id": *[0-9]*' | tail -1 | grep -o '[0-9]*$' || true)
[ -n "$uid" ] || fail "no ui request id in the event stream"
post /api/ui-claim "{\"id\": $uid}"
post /api/ui-answer "{\"id\": $uid, \"result\": \"r1 button Send\"}"
wait_for 'ui → r1 button Send' "$work/three.out"
wait_for 'Drove' "$work/three-home/journal.agel"
# browser: a real headless Chrome drives this Ultimate's own page
if [ -x "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ] || command -v google-chrome >/dev/null 2>&1 || command -v chromium >/dev/null 2>&1; then
  post /api/submit '{"text": "Check the page", "mode": "steer"}'
  n=0; until grep -q 'Browsed' "$work/three-home/journal.agel"; do n=$((n+1)); [ $n -lt 1800 ] || fail "browser turn: $(grep 'browser' "$work/three.out" | tail -3)"; sleep 0.05; done
  grep -q 'Step 3: ✓ eval → TYPED BY THE BROWSER TOOL' "$work/three.out" || fail "browser eval: $(grep -A8 'tool: browser' "$work/three.out" | head -12)"
  grep -q 'Step 4: ✗ click → .*nothing matches #nothing-here-at-all' "$work/three.out" || fail "browser failed step not reported"
  grep -q 'Screenshot: .*\.png' "$work/three.out" || fail "browser screenshot"
  pgrep -f "$work/three-home/chrome/profile" >/dev/null || fail "the shared Chrome did not stay up"
else
  echo "ext: no Chrome; skipping the browser tool"
  printf '' # keep the script's reply count aligned
fi

# push: Web Push with a VAPID JWT (ES256, checked here with openssl) and no payload
post /api/choose '{"key": "ext:push", "value": true}'
post /api/push-subscribe "{\"subscription\": {\"endpoint\": \"$base/push/dev1\", \"keys\": {\"p256dh\": \"x\", \"auth\": \"y\"}}, \"origin\": \"$url\"}"
n=0; until curl -s "$base/control/pushes" | grep -q 'push/dev1'; do n=$((n+1)); [ $n -lt 200 ] || fail "no push reached the push service"; sleep 0.05; done
grep -q 'WEB_PUSH_VAPID_KEY' "$work/user/secrets.json" || fail "no VAPID key made"
curl -s "$base/control/pushes" > "$work/pushes.json"
auth=$(grep -o '"authorization":"vapid t=[^"]*"' "$work/pushes.json" | head -1)
jwt=$(printf '%s' "$auth" | sed 's/.*t=\([^,]*\),.*/\1/'); key=$(printf '%s' "$auth" | sed 's/.*k=\([^"]*\)"$/\1/')
payload=$(perl -MMIME::Base64 -e '
  sub d { my $s = shift; $s =~ tr/-_/+\//; $s .= "=" x ((4 - length($s) % 4) % 4); decode_base64($s) }
  my ($jwt, $key, $dir) = @ARGV; my ($h, $p, $sig) = split /\./, $jwt;
  open F, ">", "$dir/signed"; print F "$h.$p"; close F;
  open F, ">", "$dir/pub.der"; print F pack("H*", "3059301306072a8648ce3d020106082a8648ce3d030107034200") . d($key); close F;
  my $raw = d($sig); my $body = "";
  my @h = (substr($raw, 0, 32), substr($raw, 32, 32)); for my $x (@h) { $x =~ s/^\x00+//; $x = "\x00$x" if ord($x) & 0x80; $body .= "\x02" . chr(length $x) . $x; }
  open F, ">", "$dir/sig.der"; print F "\x30" . chr(length $body) . $body; close F;
  print d($p);' "$jwt" "$key" "$work")
printf '%s' "$payload" | grep -q "\"aud\":\"$base\"" || fail "VAPID aud is not the push service's origin: $payload"
openssl pkey -pubin -inform DER -in "$work/pub.der" -out "$work/pub.pem" 2>/dev/null || fail "VAPID public key is not a P-256 point"
verified=$(openssl dgst -sha256 -verify "$work/pub.pem" -signature "$work/sig.der" "$work/signed" 2>&1 || true)
case "$verified" in *"Verified OK"*) ;; *) fail "VAPID signature does not verify: $verified" ;; esac
curl -s "$base/control/pushes" | grep -q '"ttl":"86400","bytes":0' || fail "push not empty with a TTL"
curl -s "$url/api/push-latest" | grep -q 'Notifications are on' || fail "push-latest"
curl -s "$url/sw.js" | grep -q 'showNotification' || fail "no service worker"
post /api/push-subscribe "{\"subscription\": {\"endpoint\": \"$base/push/gone\"}, \"origin\": \"$url\"}"
n=0; until curl -s "$base/control/pushes" | grep -q 'push/gone'; do n=$((n+1)); [ $n -lt 200 ] || fail "no push to the gone endpoint"; sleep 0.05; done
n=0; while grep -q 'push/gone' "$work/three-home/push.json"; do n=$((n+1)); [ $n -lt 200 ] || fail "a 410 subscription was kept"; sleep 0.05; done
grep -q 'push/dev1' "$work/three-home/push.json" || fail "the live subscription was dropped"

# ACP: a fake agent as the model, its permission card, Ultimate's tools over MCP, fs, Stop
printf 'from the project\n' > "$work/project/a.txt"
post /api/set-model '{"conversation": "2", "model": "acp/fake", "effort": "*"}'
post /api/submit '{"text": "hello acp", "mode": "steer"}'
wait_for 'Echo: \[Sender' "$work/three-home/journal.agel"
grep -q 'acp-session 2 "sess-1"' "$work/three-home/journal.agel" || fail "no ACP session record"
grep -q 'Looked around · completed' "$work/three-home/journal.agel" || fail "no ACP tool call in the reply"
post /api/submit '{"text": "ask permission", "mode": "steer"}'
wait_for 'acp-permission' "$work/three.events"
wait_for 'Delete build/' "$work/three.events"
post /api/acp-permission '{"conversation": "2", "option": "allow"}'
wait_for 'permission allow' "$work/three-home/journal.agel"
post /api/submit '{"text": "use mcp", "mode": "steer"}'
wait_for 'mcp tools .*memory' "$work/three-home/journal.agel"
grep 'mcp tools' "$work/three-home/journal.agel" | grep -q 'bash' && fail "the ACP agent was offered bash"
grep -q 'memory said' "$work/three-home/journal.agel" || fail "no MCP tool result"
post /api/submit '{"text": "read the file", "mode": "steer"}'
wait_for 'file says from the project' "$work/three-home/journal.agel"
post /api/submit '{"text": "go slow", "mode": "steer"}'
wait_for 'Working slowly' "$work/three.events"
post /api/stop '{"conversation": "2"}'
wait_for 'aborted' "$work/three-home/journal.agel"
post /api/submit '{"text": "after stop", "mode": "steer"}'
wait_for 'Echo: .*after stop\|after stop' "$work/three-home/journal.agel"
n=0; until grep -q 'Echo: [^"]*after stop' "$work/three-home/journal.agel"; do n=$((n+1)); [ $n -lt 300 ] || fail "no ACP turn after Stop"; sleep 0.05; done
post /api/logout '{"provider": "codex"}'
grep -q '"openai-codex"' "$work/pi/auth.json" && fail "ChatGPT not logged out"
grep -q '"github-copilot"' "$work/pi/auth.json" || fail "logging out ChatGPT dropped Copilot"
grep -q 'extension render\|extension hook' "$work/three.out" && fail "an extension failed: $(grep extension "$work/three.out" | head -3)"
echo "ext: ok ($(grep -c 'event: patch' "$work/one.events") + $(grep -c 'event: patch' "$work/two.events") + $(grep -c 'event: patch' "$work/three.events") patches)"
