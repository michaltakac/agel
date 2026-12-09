#!/bin/sh
# Go back to here, as the original's rewind: the dialog lists the steps set
# aside and the files that path touched; going back leaves those entries out
# of the model's context (the journal keeps them) with one rewound note,
# folds them in the transcript, keeps the files, refuses roots and points
# with nothing after them; summarize puts a summary into the note.
#   sh ultimate/tests/rewind.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/rewind.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-rewind.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "rewind: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { n=0; until grep -q -- "$1" "$2" 2>/dev/null; do n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1'"; sleep 0.05; done; }
mkdir -p "$work/project" "$work/user/agents" "$HOME"
# an @ultimate that may write, so the wrong path leaves a file
printf -- "---\nname: ultimate\ndescription: The standing agent.\ntools: [read, write, edit, bash]\n---\nDo the work.\n" > "$work/user/agents/ultimate.md"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4825)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/rewind/script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
post() { curl -s --max-time 30 -H 'Content-Type: application/json' -d "$2" "$url$1"; }
j="$work/home/journal.agel"
has() { printf '%s' "$1" | grep -c -- "$2" >/dev/null; }

# ---- 1. a good step, then a wrong path that writes a file
post /api/submit '{"text": "Plan it.", "mode": "steer"}' >/dev/null
wait_for 'Plan A.' "$j"
at=$(curl -s "$url/?conversation=2" | grep -o 'Go back to message #[0-9]*' | head -1 | sed 's/.*#//')
[ -n "$at" ] || fail "no Go back action on Plan A"
post /api/submit '{"text": "Try the other way.", "mode": "steer"}' >/dev/null
wait_for 'Wrote the wrong file.' "$j"
[ -f "$work/project/wrong.txt" ] || fail "the wrong path wrote nothing"
page=$(curl -s "$url/?conversation=2")
has "$page" "aria-label=\"Go back to message #$at\"" || fail "no Go back action"

# ---- 2. the dialog's preview (checked in the browser; the note below uses the same functions)
post /api/rewind-preview "{\"conversation\": \"2\", \"at\": \"$at\"}" >/dev/null

# ---- 3. go back: the note, the fold, the file stays, the model forgets
post /api/rewind "{\"conversation\": \"2\", \"at\": \"$at\"}" >/dev/null
wait_for "rewind 2 $at" "$j"
wait_for 'lineage.rewound\] The user went back to entry' "$j"
grep -q 'wrong.txt (3 lines)' "$j" || fail "the note lacks the file"
[ -f "$work/project/wrong.txt" ] || fail "the file went away"
page=$(curl -s "$url/?conversation=2")
has "$page" 'steps set aside · show' || fail "no fold"
post /api/submit '{"text": "What next?", "mode": "steer"}' >/dev/null
wait_for 'saw Wrote the wrong file.: no' "$j"

# ---- 4. refusals; summarize
post /api/rewind '{"conversation": "1", "at": "1"}' >/dev/null
grep -q 'saw Wrote the wrong file.: yes' "$j" && fail "the model still saw the set-aside path"
last=$(curl -s "$url/?conversation=2" | grep -o 'Go back to message #[0-9]*' | tail -1 | sed 's/.*#//')
post /api/rewind "{\"conversation\": \"2\", \"at\": \"$last\"}" >/dev/null
[ "$(grep -c "^([0-9]* rewind " "$j")" = 1 ] || fail "a refused rewind went through"
post /api/submit '{"text": "Again.", "mode": "steer"}' >/dev/null
wait_for 'saw Plan A.: yes' "$j"
post /api/rewind "{\"conversation\": \"2\", \"at\": \"$last\", \"summarize\": \"yes\"}" >/dev/null
wait_for 'What that path did:' "$j"
echo "rewind: ok"
