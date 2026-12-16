#!/bin/sh
# Notification actions, as the original's: a question's push carries Reply
# and, when every question has a recommended answer, Approve; tapping opens
# the Inbox item; both actions answer through /api/push-answer while the
# question is open; answered questions' tags are listed for closing.
#   sh ultimate/tests/push-actions.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/push-actions.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-push-actions.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "push-actions: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4839)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/push-actions-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
j="$work/home/journal.agel"
send() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "{\"text\": \"$1\", \"mode\": \"steer\"}" "$url/api/submit" || true; }
answer() { # call, then approve or the reply text
  if [ "$2" = approve ]; then printf '{"conversation": 2, "call": "%s", "approve": true}' "$1" > "$work/body"
  else printf '{"conversation": 2, "call": "%s", "text": "%s"}' "$1" "$2" > "$work/body"; fi
  curl -s --max-time 30 -o "$work/answer" -w '%{http_code}' -H 'Content-Type: application/json' --data-binary @"$work/body" "$url/api/push-answer"
}
expect() { printf '%s' "$1" | grep -qF -- "$2" || fail "$3"; }

curl -s -o /dev/null -H 'Content-Type: application/json' -d '{"key": "ext:push", "value": true}' "$url/api/choose"
send "Ship?"
n=0; until curl -s "$url/api/push-latest" | grep -q '"approve":true'; do n=$((n + 1)); [ $n -lt 300 ] || fail "no question push: $(curl -s "$url/api/push-latest")"; sleep 0.05; done
m=$(curl -s "$url/api/push-latest")
# a dashboard poll while a question is open names it, and does not fail
expect "$(curl -s "$url/api/status")" '"first":{"text":"' "the open question in /api/status"
expect "$(curl -s "$url/api/status")" 'Ship it?' "its text"
expect "$m" '"reply":true' "Reply on a question"
expect "$m" '"path":"/?surface=inbox&item=q:' "tapping opens the Inbox item"
call=$(printf '%s' "$m" | sed -n 's/.*"call":"\([^"]*\)".*/\1/p')
[ -n "$call" ] || fail "no call in the push: $m"
[ "$(answer "nope" "approve")" = 409 ] || fail "an unknown question was answered"
[ "$(answer "$call" "approve")" = 200 ] || fail "Approve failed: $(cat "$work/answer")"
wait_for 'Shipped.' "$j"
grep -q '1a. Ship it?: Yes' "$j" || fail "Approve did not take the recommended answer"
expect "$(curl -s "$url/api/push-latest")" "\"closed\":[\"ask-$call\"" "the answered question's tag is closed"
[ "$(answer "$call" "approve")" = 409 ] || fail "an answered question was answered again"

send "Name?"
n=0; until curl -s "$url/api/push-latest" | grep -q 'What should we call it'; do n=$((n + 1)); [ $n -lt 300 ] || fail "no second question push"; sleep 0.05; done
m=$(curl -s "$url/api/push-latest")
expect "$m" '"approve":false' "no Approve without a recommended answer"
call2=$(printf '%s' "$m" | sed -n 's/.*"call":"\([^"]*\)".*/\1/p')
[ "$(answer "$call2" "approve")" = 409 ] || fail "Approve without recommendations"
[ "$(answer "$call2" "Blue Heron")" = 200 ] || fail "Reply failed: $(cat "$work/answer")"
wait_for 'Named it.' "$j"
grep -q '1: Blue Heron' "$j" || fail "Reply's text was not the answer"
curl -s "$url/sw.js" | grep -q "action: 'reply', type: 'text'" || fail "the service worker offers no Reply"
echo "push-actions: ok"
