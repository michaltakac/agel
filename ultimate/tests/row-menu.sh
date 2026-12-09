#!/bin/sh
# The sidebar row's … menu, as the original's: the menu on a branch row,
# Rename, Conclude with the pending-work dialog (an uncommitted file in
# the branch's checkout keeps it, "Conclude anyway" concludes and keeps the
# checkout), then Resume, and Compact context disabled while it works.
#   sh ultimate/tests/row-menu.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/row-menu.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-rowmenu.XXXXXX")
pid=""
sse=""
cleanup() { [ -n "$sse" ] && kill "$sse" 2>/dev/null; [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "row-menu: FAIL: $*"; tail -30 "$work/out"; exit 1; }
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
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/row-menu-script.agel" > "$work/out" 2>&1 &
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

# ---- the branch runs and leaves b.txt uncommitted in its checkout
post /api/submit '{"text": "Start feature B.", "mode": "steer"}'
wait_for 'Wrote b.txt; not committed.' "$j"
wait_for 'Started the branch.' "$j"
page=$(curl -s "$url/")
expect "$page" 'data-row-menu="3"' "the row menu on the branch row"
expect "$page" 'Workspace details' "menu item"
expect "$page" 'href="?surface=review&amp;conversation=3"\|href="?surface=review&conversation=3"' "Review changes link"
expect "$page" 'data-action="row-rename" data-conversation="3"' "Rename"
expect "$page" 'data-post="/api/row-conclude" data-arg-conversation="3"' "Conclude"
expect "$page" 'data-row-title' "the title marked for inline rename"

# ---- in flight: the scout under its branch, the checkout's edits, unread
expect "$page" 'data-child-row="4"' "the subagent nested under its branch"
expect "$page" 'data-row-edits' "the branch's uncommitted edits"
expect "$page" '+ 1 edit' "the edit count"
expect "$page" 'data-unread' "the unread mark on a branch never opened"
post /api/view '{"conversation": "3"}'
post /api/view '{"conversation": "2"}'
wait_for '"seen:3"' "$j"
page=$(curl -s "$url/")
printf '%s' "$page" | grep -q 'data-unread' && fail "still unread after it was opened"
(cd "$(sed -n 's/.* workspace 3 "\([^"]*\)".*/\1/p' "$j" | head -1)" && git add b.txt && git -c user.name=t -c user.email=t@example.com commit -qm b)
post /api/row-rename '{"conversation": 3, "title": "Feature B"}'
wait_for 'data-row-commits' "$work/events"
expect "$(curl -s "$url/")" '1 commit</span>' "the commit count after a commit in the checkout"
(cd "$(sed -n 's/.* workspace 3 "\([^"]*\)".*/\1/p' "$j" | head -1)" && echo c > c.txt)

# ---- Rename
post /api/row-rename '{"conversation": 3, "title": "Feature B, renamed"}'
wait_for '"Feature B, renamed"' "$j"
expect "$(curl -s "$url/")" 'Feature B, renamed' "the new title in the sidebar"

# ---- Conclude: the uncommitted file opens the dialog, nothing concludes
post /api/row-conclude '{"conversation": 3}'
wait_for 'data-row-pending' "$work/events"
expect "$(cat "$work/events")" '1 uncommitted file(s), 1 unlanded commit(s)' "the dialog names the work"
expect "$(cat "$work/events")" 'Conclude anyway' "the dialog's button"
grep -q '(status 3 concluded)\|status 3 concluded' "$j" && fail "concluded despite pending work"
# Conclude anyway: concluded, its checkout kept
post /api/row-conclude '{"conversation": 3, "confirm": "1"}'
wait_for 'status 3 concluded' "$j"
dir=$(sed -n 's/.* workspace 3 "\([^"]*\)".*/\1/p' "$j" | head -1)
[ -n "$dir" ] && [ -f "$dir/c.txt" ] || fail "the pending checkout was not kept ($dir)"
page=$(curl -s "$url/")
expect "$page" 'data-post="/api/row-resume" data-arg-conversation="3"' "Resume on a concluded row"

# ---- Resume
post /api/row-resume '{"conversation": 3}'
wait_for 'status 3 open' "$j"
expect "$(curl -s "$url/")" 'data-post="/api/row-conclude" data-arg-conversation="3"' "Conclude again after Resume"
# ---- input to a concluded branch resumes it
post /api/row-conclude '{"conversation": 3, "confirm": "1"}'
[ "$(grep -c 'status 3 concluded' "$j")" -ge 2 ] || { n=0; until [ "$(grep -c 'status 3 concluded' "$j")" -ge 2 ]; do n=$((n+1)); [ $n -lt 200 ] || fail "second conclude"; sleep 0.05; done; }
post /api/view '{"conversation": "3"}'
post /api/submit '{"text": "One more thing on B.", "mode": "steer"}'
n=0; until [ "$(grep -c 'status 3 open' "$j")" -ge 2 ]; do n=$((n+1)); [ $n -lt 200 ] || fail "input did not resume the concluded branch"; sleep 0.05; done

# ---- boot sweep: an orphaned clean checkout goes, the kept one with work stays
kill "$sse" 2>/dev/null; sse=""
kill "$pid"; wait "$pid" 2>/dev/null || true; pid=""
git -C "$work/project" worktree add -q -b orphan "$work/home/worktrees/99" main
[ -d "$work/home/worktrees/99" ] || fail "could not make the orphan"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/row-menu-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not restart"; sleep 0.1; done
[ -d "$work/home/worktrees/99" ] && fail "the orphaned clean checkout was not swept"
[ -f "$dir/c.txt" ] || fail "the checkout with work was swept"
echo "row-menu: ok"
