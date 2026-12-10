#!/bin/sh
# A home a headless run made, opened in the browser UI: run-mode journals
# record entries without times, and the server's first tick (the idle
# automations ask when the last entry was) must not fail on that.
#
#   sh ultimate/tests/run-then-web.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/run-then-web.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-run-web.XXXXXX")
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$work/project" "$work/user"
git -C "$work/project" init -q -b main
printf '(ultimate "Hello from a headless run.")\n' > "$work/script.agel"
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --provider scripted --script "$work/script.agel" --input "Hi." > "$work/run.out" 2>&1 || { cat "$work/run.out"; echo "run-then-web: FAIL (run)"; exit 1; }
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4813)
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" --home "$work/home" \
  --user-dir "$work/user" --provider scripted --script "$work/script.agel" > "$work/out" 2>&1 &
pid=$!
fail() { echo "run-then-web: FAIL: $*"; cat "$work/out"; exit 1; }
n=0; until grep -q '^Ultimate: http' "$work/out" 2>/dev/null; do n=$((n+1)); [ $n -lt 100 ] || fail "no server"; sleep 0.1; done
sleep 3   # past the first ticks
kill -0 "$pid" 2>/dev/null || fail "the server exited"
curl -s "http://127.0.0.1:$port/" | grep -q 'Hello from a headless run' || fail "the page does not show the run's reply"
echo "run-then-web: ok"
