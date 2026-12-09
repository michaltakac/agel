#!/bin/sh
# The Secrets panel, as the original's: secrets that enabled extensions
# declare (description, needed by, Get a key, missing), stored ones with
# 'set · <ago>', a name checked against ^[A-Z][A-Z0-9_]*$, Replace, a
# delete that asks first, and a status-line warning while one is missing.
#   sh ultimate/tests/secrets.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/secrets.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-secrets.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "secrets: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"

mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4823)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/health-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
curl -s -N --max-time 120 "$url/events?c=2" > "$work/events" &
wait_for 'event: hello' "$work/events"
sid=$(grep -m1 -A1 'event: hello' "$work/events" | sed -n 's/^data: //p')
post() { body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/; s/{, /{/"); curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$body" "$url$1" || true; }
expect() { printf '%s' "$1" | grep -qF -- "$2" || fail "$3"; }
panel() { curl -s "$url/?panel=secrets"; }

# ---- declared secrets of enabled extensions, missing
p=$(panel)
expect "$p" 'PARALLEL_API_KEY' "a declared secret is listed"
expect "$p" 'parallel.ai API key for web search and fetch' "its description"
expect "$p" 'needed by web' "needed by"
expect "$p" 'href="https://platform.parallel.ai"' "Get a key link"
expect "$p" 'data-secret-state="missing"' "missing state"
expect "$(curl -s "$url/")" 'data-missing-secrets' "status line warns about missing secrets"

# ---- a bad name is refused; a good one is set, with its time
post /api/secret-set '{"name": "bad-name", "value": "x"}'
grep -q 'bad-name' "$work/user/secrets.json" 2>/dev/null && fail "a bad name was stored"
wait_for "capital letters, digits" "$work/events"
post /api/secret-set '{"name": "PARALLEL_API_KEY", "value": "sekret-1"}'
n=0; until grep -q 'sekret-1' "$work/user/secrets.json" 2>/dev/null; do n=$((n + 1)); [ $n -lt 100 ] || fail "the value was not stored"; sleep 0.05; done
true || "the value was not stored"
p=$(panel)
expect "$p" 'data-secret-state="set">set · ' "set with its age"
expect "$p" '>Replace<' "Replace on a set secret"
printf '%s' "$p" | grep -q 'sekret-1' && fail "the page shows a value"
grep -q 'sekret-1' "$work/home/journal.agel" 2>/dev/null && fail "the journal holds a value"
n=0; post /api/secret-set '{"name": "MY_TOKEN", "value": "t"}'
until panel | grep -qF "no enabled extension needs it"; do n=$((n + 1)); [ $n -lt 100 ] || fail "a stored secret no extension declares"; sleep 0.05; done

# ---- delete asks first; confirm removes it
post /api/panel '{"tab": "secrets"}'
post /api/secret-delete '{"name": "MY_TOKEN"}'
grep -q 'MY_TOKEN' "$work/user/secrets.json" || fail "delete did not ask first"
wait_for 'Delete MY_TOKEN?' "$work/events"
post /api/secret-delete '{"name": "MY_TOKEN", "confirm": "1"}'
n=0; while grep -q 'MY_TOKEN' "$work/user/secrets.json"; do n=$((n + 1)); [ $n -lt 100 ] || fail "the confirmed delete kept it"; sleep 0.05; done
true || "the confirmed delete kept it"
echo "secrets: ok"
