#!/bin/sh
# First run without a provider: Get ready folds the API-key providers so the
# model choice and Continue are close, its overlay scrolls in a small window,
# Continue takes the chosen model's provider (the form also carries each key
# row's hidden provider field), and a message before any choice says what to do.
#   sh ultimate/tests/getready.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/getready.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-getready.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "getready: FAIL: $*"; tail -30 "$work/out"; exit 1; }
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
  --home "$work/home" --user-dir "$work/user" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
j="$work/home/journal.agel"
post() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$2" "$url/api/$1" || true; }

curl -s --max-time 30 "$url/" > "$work/page.html"
grep -q '<h2>Get ready</h2>' "$work/page.html" || fail "the first page has no Get ready"
grep -q '<details class="more-providers"><summary>API-key providers · [0-9]' "$work/page.html" || fail "API-key providers are not folded"
# the fold comes before the model choice, and holds the key rows
python3 - "$work/page.html" <<'PY' || fail "the fold does not hold the key rows before the model choice"
import sys
h = open(sys.argv[1]).read()
a = h.index('<details class="more-providers">'); b = h.index('</details>', a); c = h.index('Choose a model')
assert b < c and 'api/key-login' in h[a:b] and 'api/key-login' not in h[:a]
PY
curl -s --max-time 30 "$url/ui.css" | grep -q '^\.overlay {.*overflow-y: auto' || fail "the dialog overlay does not scroll"

post submit '{"text": "hello", "mode": "steer"}'
wait_for 'No model is chosen yet' "$j"

post choose '{"key": "onboarded", "value": true}'
post getready '{"model": "claude-code/opus", "provider": "zai", "key": ""}'
wait_for 'choose "ready-done" #t' "$j"
grep -q 'choose "provider" "claude-code"' "$j" || fail "Continue did not take the model's provider: $(grep 'choose "provider"' "$j")"
grep -q 'choose "model" "opus"' "$j" || fail "Continue did not take the model"
curl -s --max-time 30 "$url/" | grep -q '<h2>Get ready</h2>' && fail "Get ready is still open after Continue"
echo "getready: ok"
