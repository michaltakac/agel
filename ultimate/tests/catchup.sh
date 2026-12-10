#!/bin/sh
# Catch-up on resume, as the original's lineage: an idle branch that gets
# input first hears of new target commits that touch files it changed, with
# their conversation and paths, and its checkout's behind count; commits
# that touch none of its files are not listed; nothing new, no note.
#   sh ultimate/tests/catchup.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/catchup.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-catchup.XXXXXX")
pid=""
sse=""
cleanup() { [ -n "$sse" ] && kill "$sse" 2>/dev/null; [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "catchup: FAIL: $*"; tail -30 "$work/out"; exit 1; }
expect() { grep -q -- "$2" <<EOF || fail "$3: no '$2'"
$1
EOF
}
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4817)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/catchup-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
j="$work/home/journal.agel"
curl -s -N --max-time 300 "$url/events?c=2" > "$work/events" &
sse=$!
wait_for 'event: hello' "$work/events"
sid=$(grep -m1 -A1 'event: hello' "$work/events" | sed -n 's/^data: //p')
post() { # path json, as the page the event stream opened
  body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/; s/{, /{/")
  curl -s --max-time 30 -o "$work/last-post" -H 'Content-Type: application/json' -d "$body" "$url$1" || true
}

# ---- the branch runs and leaves b.txt in its checkout
post /api/submit '{"text": "Start feature B.", "mode": "steer"}'
wait_for 'Wrote b.txt; not committed.' "$j"
wait_for 'Noted the branch report.' "$j"
grep -q '(lineage-seen 3\| lineage-seen 3 ' "$j" || fail "no baseline for the branch"

# ---- main moves: one commit touches b.txt (made by #2), one does not
g() { git -C "$work/project" -c user.name=t -c user.email=t@example.com "$@"; }
echo main-b > "$work/project/b.txt"; g add b.txt; g commit -qm "Add b on main" -m "Ultimate-Conversation: 2"
echo other > "$work/project/other.txt"; g add other.txt; g commit -qm "Unrelated change"

# ---- input to the idle branch: the note comes first
post /api/view '{"conversation": "3"}'
post /api/submit '{"text": "Carry on with B.", "mode": "steer"}'
wait_for 'overlap your checkout' "$j"
note=$(grep 'overlap your checkout' "$j" | head -1)
printf '%s' "$note" | grep -q '1 new commits on main overlap your checkout' || fail "overlap count: $note"
printf '%s' "$note" | grep -q 'Add b on main · #2' || fail "the commit and its conversation: $note"
printf '%s' "$note" | grep -q '`b.txt`' || fail "the overlapping path: $note"
printf '%s' "$note" | grep -q 'Unrelated change' && fail "a commit touching none of its files was listed"
printf '%s' "$note" | grep -q '2 commits behind main' || fail "the behind count: $note"
# the note sits before the input
nl=$(grep -n 'overlap your checkout' "$j" | head -1 | cut -d: -f1); il=$(grep -n 'Carry on with B.' "$j" | head -1 | cut -d: -f1)
[ "$nl" -lt "$il" ] || fail "the note came after the input"

# ---- nothing new: no second note
n=0; until grep -q '"Carry on with B."' "$j" && ! grep -q 'ready 3 #t)$' "$(echo "$j")" 2>/dev/null; do n=$((n+1)); [ $n -lt 100 ] || break; sleep 0.05; done
sleep 1
post /api/submit '{"text": "And once more.", "mode": "steer"}'
wait_for 'And once more.' "$j"
[ "$(grep -c 'overlap your checkout' "$j")" = 1 ] || fail "a note without new commits"
echo "catchup: ok"
