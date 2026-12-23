#!/bin/sh
# Provider health, as the original's: failures classified by their text
# into <user dir>/health.json. An auth failure warns at once ("login is
# broken"), a success ends it; capacity and request failures never warn;
# transient failures warn at the third in a row; a login change resets.
#   sh ultimate/tests/health.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/health.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-health.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "health: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4819)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/health-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
j="$work/home/journal.agel"; h="$work/user/health.json"
send() { # text, then wait for the n-th model failure or reply
  curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "{\"text\": \"$1\", \"mode\": \"steer\"}" "$url/api/submit" || true
}
fails() { grep -c 'The model failed' "$j" 2>/dev/null || echo 0; }
wait_fails() { n=0; until [ "$(fails)" -ge "$1" ]; do n=$((n + 1)); [ $n -lt 600 ] || fail "waited for failure $1"; sleep 0.05; done; sleep 0.3; }
status() { curl -s "$url/" | grep -o 'data-health="[^"]*" data-cause="[^"]*"' || true; }

# ---- auth: failing at once; a success ends it
send "one"; wait_fails 1
[ "$(status)" = 'data-health="scripted" data-cause="auth"' ] || fail "auth did not warn at once: '$(status)' $(cat "$h" 2>/dev/null)"
curl -s "$url/" | grep -q 'login is broken' || fail "no 'login is broken'"
send "again"; wait_for 'Back after the login.' "$j"; sleep 0.3
[ -z "$(status)" ] || fail "a success did not end the warning"
grep -q '"lastOk"' "$h" || fail "no lastOk in health.json"

# ---- capacity and request failures never warn
send "two"; wait_fails 2
[ -z "$(status)" ] || fail "an overload warned"
grep -q 'overloaded_error' "$h" || fail "the capacity error was not kept as the last error"
send "again"; wait_for 'Fine after the limit.' "$j"
send "three"; wait_fails 3
[ -z "$(status)" ] || fail "a refused request warned"
send "again"; wait_for 'Fine after the refusal.' "$j"

# ---- transient: two in a row do not warn, the third does
send "four"; wait_fails 4
send "retry"; wait_fails 5
[ -z "$(status)" ] || fail "two transient failures warned"
send "retry"; wait_fails 6
[ "$(status)" = 'data-health="scripted" data-cause="transient"' ] || fail "three transient failures did not warn: '$(status)'"
send "retry"; wait_for 'Fine after the outage.' "$j"; sleep 0.3
[ -z "$(status)" ] || fail "the success after the outage did not end it"
# ---- /api/status carries the original's fields; the two runs that failed for good
# (the login and the refused request) wait in the Inbox until dismissed
st=$(curl -s "$url/api/status")
for k in '"at":' '"generation":1' '"questions":{"count":0' '"waiting":2' '"busy":' '"idle":0' '"providers":[{"provider":"scripted","state":"ok"}]' '"failures":[' '"name":"health","source":"builtin","enabled":true' '"head":'; do
  printf '%s' "$st" | grep -qF -- "$k" || fail "status has no $k: $st"
done
curl -s "$url/api/status?since=99999999999999" | grep -qE '"failures":(\[\]|null)' || fail "since does not filter failures: $(curl -s "$url/api/status?since=99999999999999")"
echo "health: ok"
