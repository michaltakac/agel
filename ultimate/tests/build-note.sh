#!/bin/sh
# The build note, as the original's prompt.build: the input that starts a
# run gets one note when the clone's build changed since the last run, naming
# what landed (by Ultimate-Conversation trailer, else subject) and, for
# @ultimate, changed instructions and docs; the transcript shows a divider.
#   sh ultimate/tests/build-note.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/build-note.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-build-note.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "build-note: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$work/clone/docs" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
cp -R "$root/ultimate/agents" "$root/ultimate/skills" "$work/clone/"
echo "Be kind." > "$work/clone/AGENTS.md"; echo "# A" > "$work/clone/docs/a.md"
g() { git -C "$work/clone" -c user.name=t -c user.email=t@example.com "$@"; }
g init -q -b main; g add -A; g commit -qm init
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4837)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --clone "$work/clone" --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/build-note-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
j="$work/home/journal.agel"
send() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "{\"text\": \"$1\", \"mode\": \"steer\"}" "$url/api/submit" || true; }

send "one"; wait_for 'First answer.' "$j"
grep -q 'Build changed: ' "$j" && fail "a note on the first run"
# the clone moves: a landing named by its trailer, a hand commit, instructions and docs
echo "Be kinder." > "$work/clone/AGENTS.md"; g commit -qam "Kinder instructions" -m "Ultimate-Conversation: 2"
echo "# A, revised" > "$work/clone/docs/a.md"; g commit -qam "Revise the docs"
send "two"; wait_for 'Second answer.' "$j"
note=$(grep -o 'Build changed: [^"]*' "$j" | head -1)
case "$note" in *" → "*) ;; *) fail "no build note: $note" ;; esac
printf '%s' "$note" | grep -q 'landed: Revise the docs, .* (#2)' || fail "the landed branches: $note"
printf '%s' "$note" | grep -qF 'Instructions changed: AGENTS.md' || fail "instructions: $note"
printf '%s' "$note" | grep -qF 'Docs changed: docs/a.md' || fail "docs: $note"
page=$(curl -s "$url/?conversation=2")
printf '%s' "$page" | grep -q 'class="divider entry build-note"' || fail "no divider"
printf '%s' "$page" | grep -qF '↻ Reloaded · ' || fail "the divider's text"
send "three"; wait_for 'Third answer.' "$j"
[ "$(grep -c 'Build changed: ' "$j")" = 1 ] || fail "a second note without a change"
echo "build-note: ok"
