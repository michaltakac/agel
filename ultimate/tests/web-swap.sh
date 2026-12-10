#!/bin/sh
# The web server under the supervisor: @ultimate calls (restart), the core
# exits 75, the supervisor self-tests and swaps it, and the server comes
# back on the same port with the conversation carrying on.
#
#   sh ultimate/tests/web-swap.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/web-swap.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-web-swap.XXXXXX")
# Never the real logins: Claude Code's, the Codex CLI's and Pi's stay out.
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
sup=""
cleanup() { [ -n "$sup" ] && { pkill -P "$sup" 2>/dev/null; kill "$sup" 2>/dev/null; wait "$sup" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$work/project" "$work/user" "$work/clone/extensions"
git -C "$work/project" init -q -b main
for f in $(cat "$root/ultimate/manifest") manifest codemode-lib.agel supervisor.agel ultimate-supervised; do cp "$root/ultimate/$f" "$work/clone/$f"; done
cp -R "$root/ultimate/agents" "$work/clone/agents"
printf '(ultimate "Swapping.\\n```call\\n(restart)\\n```" "Back after the swap.")\n' > "$work/script.agel"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4812)
AGEL_HOST="$host" ULTIMATE_CLONE="$work/clone" "$work/clone/ultimate-supervised" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$work/script.agel" > "$work/out" 2>&1 &
sup=$!
fail() { echo "web-swap: FAIL: $*"; cat "$work/out"; exit 1; }
n=0; until grep -q '^Ultimate: http' "$work/out" 2>/dev/null; do n=$((n+1)); [ $n -lt 100 ] || fail "no server"; sleep 0.1; done
curl -s -o /dev/null -X POST -d '{"text": "swap please", "mode": "steer"}' "http://127.0.0.1:$port/api/submit"
n=0; until grep -q 'Back after the swap' "$work/home/journal.agel" 2>/dev/null; do n=$((n+1)); [ $n -lt 600 ] || fail "no reply after the swap"; sleep 0.1; done
[ "$(grep -c '^Ultimate: http' "$work/out")" = 2 ] || fail "the server did not restart"
grep -q 'swapped to core generation 2' "$work/out" || fail "no swap"
curl -s "http://127.0.0.1:$port/api/status" | grep -q '"provider":"scripted"' || fail "not serving after the swap"
n=0; until curl -s "http://127.0.0.1:$port/api/status" | grep -q '"generation":2'; do n=$((n+1)); [ $n -lt 100 ] || fail "status did not report generation 2 after the swap"; sleep 0.1; done
echo "web-swap: ok"
