#!/bin/sh
# ShowMe end to end, with a scripted model and headless Chrome: a branch
# starts a preview (the instance tool) and asks about it; ShowMe rewrites
# the brief, records a route, fails a replay on a label the page lacks,
# saves again, verifies through the walkthrough page (player in this host,
# runner inside the preview) and the card offers "Show me"; a broken step
# from the player re-records it (repair) and the card says the route
# changed. Skipped without Chrome.
#   sh ultimate/tests/showme.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/showme.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
export AGEL_HOST="$host"   # previews start on the same host, from any directory
chrome=""
for c in "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" "$(command -v google-chrome || true)" "$(command -v chromium || true)" "$(command -v chromium-browser || true)"; do
  [ -n "$c" ] && [ -x "$c" ] && chrome=$c && break
done
[ -n "$chrome" ] || { echo "showme: skipped (no Chrome)"; exit 0; }
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-showme.XXXXXX")
pids=""
cleanup() {
  for p in $pids; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done || true
  pkill -f "$work/" 2>/dev/null || true
  n=0; while pgrep -f "$work/" >/dev/null 2>&1 && [ $n -lt 50 ]; do n=$((n+1)); sleep 0.1; done
  pkill -9 -f "$work/" 2>/dev/null || true
  [ -n "${KEEP:-}" ] || rm -rf "$work" 2>/dev/null || { sleep 1; rm -rf "$work"; } || true
}
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "showme: FAIL: $*"; for f in "$work"/*.out; do echo "--- $f"; tail -30 "$f"; done; exit 1; }
wait_for() { # pattern file [tenths]
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt "${3:-600}" ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.1
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A && git -c user.name=t -c user.email=t@example.com commit -qm init)
printf '{"extensions": {"enable": ["showme"]}}' > "$work/user/settings.json"
"$root/ultimate/ultimate" web --port 0 --no-open --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --provider scripted --script "$here/ext/showme-script.agel" > "$work/server.out" 2>&1 &
pids="$pids $!"
wait_for '^Ultimate: http' "$work/server.out" 100
url=$(sed -n 's/^Ultimate: //p' "$work/server.out" | head -1)
curl -s -N --max-time 3000 "$url/events" > "$work/page.events" &
pids="$pids $!"
wait_for 'event: hello' "$work/page.events"
sid=$(grep -m1 -A1 'event: hello' "$work/page.events" | sed -n 's/^data: //p')
post() {
  body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/")
  code=$(curl -s --max-time 30 -o "$work/last-post" -w '%{http_code}' -H 'Content-Type: application/json' -d "$body" "$url$1")
  case "$code" in 2*) ;; *) fail "POST $1 answered $code: $(cat "$work/last-post")" ;; esac
}
journal="$work/home/journal.agel"
post /api/submit '{"text": "List every extension in the panel, then ask me about it.", "mode": "steer"}'
wait_for 'Preview running at' "$journal" 900
wait_for '"state" "briefing"' "$journal"
wait_for '"state" "recording"' "$journal" 900
# the recorder never sees the branch's own words or file names
rec=$(grep '"state" "recording"' "$journal" | head -1)
case "$rec" in *"Does it read well"*|*src/panel*) fail "the recorder got the question word for word" ;; esac
case "$rec" in *"which extensions are on"*) ;; *) fail "the recorder did not get the brief" ;; esac
case "$rec" in *"List every extension in the panel"*) ;; *) fail "the recorder did not get the person's input" ;; esac
wait_for 'showme-verify-failed' "$journal" 1200
grep 'showme-verify-failed' "$journal" | grep -q 'No such control anywhere' || fail "the failed replay's reason: $(grep showme-verify "$journal")"
wait_for 'showme-verified' "$journal" 1200
call=$(sed -n 's/^.* showme-verified 2 "\([^"]*\)".*$/\1/p' "$journal" | head -1)
[ -n "$call" ] || fail "no verified call id"
script=$(curl -s "$url/api/showme-script?id=2:$call")
case "$script" in *'"state":"ready"'*'"label":"Extensions"'*) ;; *) fail "script: $script" ;; esac
page=$(curl -s "$url/?showme=2:$call")
case "$page" in *'data-id="2:'*'/showme.js'*) ;; *) fail "walkthrough page: $(printf '%s' "$page" | head -c 400)" ;; esac
post /api/view '{"conversation": "2"}'
wait_for 'Show me · 2 steps' "$work/page.events" 300
[ "$(curl -s -o /dev/null -w '%{http_code}' "$url/api/showme-script?id=2:$call&verify=stale")" = 200 ] || fail "script with a stale token"
# a stale token cannot mark anything verified
stale=$(curl -s -w " %{http_code}" -H "Content-Type: application/json" -d "{\"id\": \"2:$call\", \"token\": \"stale\", \"ok\": true}" "$url/api/showme-verified")
case "$stale" in *" 409") ;; *) fail "a stale token verified: $stale" ;; esac
# the player reports a broken step: ShowMe repairs the route
curl -s -H 'Content-Type: application/json' -d "{\"id\": \"2:$call\", \"step\": 1, \"reason\": \"no control \\\"Agents\\\" on the page\"}" "$url/api/showme-repair" > /dev/null
wait_for '"state" "repairing"' "$journal"
n=0; until [ "$(grep -c 'showme-verified' "$journal")" -ge 2 ]; do n=$((n+1)); [ $n -lt 1200 ] || fail "repair was not verified"; sleep 0.1; done
wait_for 'Show me · 1 step · route changed' "$work/page.events" 300
grep -q 'extension render\|extension hook' "$work/server.out" && fail "an extension failed: $(grep extension "$work/server.out" | head -3)"
echo "showme: ok (2 recordings, 1 failed replay, 1 repair)"
