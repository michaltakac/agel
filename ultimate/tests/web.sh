#!/bin/sh
# The web UI over HTTP on the scripted provider: the page and its assets,
# the event stream (hello, then patches), a message from the composer, a
# question card answered from the page, the plan and the to-do it leaves,
# and the state endpoint. Uses curl as the browser.
#
#   sh ultimate/tests/web.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/web.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-web.XXXXXX")
# Never the real logins: Claude Code's, the Codex CLI's and Pi's stay out.
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
server=""
stream=""
cleanup() {
  [ -n "$stream" ] && { kill "$stream" 2>/dev/null; wait "$stream" 2>/dev/null; } || true
  [ -n "$server" ] && { kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; } || true
  [ -n "${KEEP:-}" ] || rm -rf "$work"
}
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$work/project" "$work/user"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
  git -c user.name=Agel -c user.email=agel@example.invalid commit -qm init)

AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/web/script.agel" \
  > "$work/server.out" 2>&1 &
server=$!

fail() { echo "web: FAIL: $*"; echo "--- server"; cat "$work/server.out"; exit 1; }
n=0
until grep -q '^Ultimate: http' "$work/server.out" 2>/dev/null; do
  n=$((n + 1)); [ $n -lt 100 ] || fail "server did not start"; sleep 0.1
done
url=$(sed -n 's/^Ultimate: //p' "$work/server.out" | head -1)

get() { curl -s --max-time 60 "$url$1"; }
post() { curl -s --max-time 60 -o "$work/last-post" -w '%{http_code}' -H 'Content-Type: application/json' -d "$2" "$url$1"; }
expect() { printf '%s' "$1" | grep -q -- "$2" || fail "$3: no '$2'"; }
wait_for() {
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 200 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}

page=$(get /)
expect "$page" 'class="shell"' "page"
expect "$page" 'Get ready' "page (setup dialog)"
expect "$page" 'Ask Ultimate anything' "page (composer)"
expect "$page" 'Dream after a pause' "page (automations)"
expect "$(get /ui.css)" '--accent' "stylesheet"
expect "$(get /ui.js)" 'EventSource' "script"
[ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: evil.example' "$url/")" = 403 ] || fail "foreign Host admitted"

curl -s -N --max-time 600 "$url/events" > "$work/events" &
stream=$!
wait_for 'event: hello' "$work/events"

[ "$(post /api/submit '{"text": "Make hello greet by name", "mode": "steer"}')" = 204 ] || fail "submit"
wait_for 'data-arg-call=' "$work/events"
wait_for 'waits on you' "$work/events"
call=$(grep -o 'data-arg-call="[^"]*"' "$work/events" | head -1 | sed 's/data-arg-call="//; s/"$//')
expect "$(get /api/state)" '"questions": *1' "state (one open question)"
inbox=$(get '/?surface=inbox')
expect "$inbox" 'Waiting on you · <span class="text-amber-700 dark:text-amber-300">1</span>' "inbox (header)"
expect "$inbox" 'oldest first' "inbox (order)"
expect "$inbox" 'data-inbox-item' "inbox (detail pane)"
expect "$inbox" 'data-open-branch' "inbox (open in branch)"
expect "$inbox" 'data-undo' "inbox (undo window on the card)"

# Talk it through: a read-only side chat forked from the asker drafts the picks; nothing is sent
[ "$(post /api/talk-question "$(printf '{"conversation": 2, "call": "%s"}' "$call")")" = 204 ] || fail "talk-question"
expect "$(get '/?surface=inbox')" 'data-talk-thread' "inbox (side chat under the card)"
[ "$(post /api/talk-say "$(printf '{"call": "%s", "text": "take friend"}' "$call")")" = 204 ] || fail "talk-say"
n=0; until grep -q ' draft "' "$work/home/journal.agel"; do n=$((n+1)); [ $n -lt 200 ] || fail "no draft"; sleep 0.05; done
n=0; until get '/?surface=inbox' | grep -q 'send it when you are ready'; do n=$((n+1)); [ $n -lt 200 ] || fail "side chat reply"; sleep 0.05; done
inbox=$(get '/?surface=inbox')
expect "$inbox" 'value="friend" checked' "draft picks the option"
expect "$inbox" 'picked in the side chat</textarea>' "draft fills the note"
expect "$(get /api/state)" '"questions": *1' "draft does not send"
grep -q 'agent "side-question"\|"side-question"' "$work/home/journal.agel" || fail "side chat is not the read-only agent"

answer=$(printf '{"conversation": 2, "call": "%s", "a0": "friend"}' "$call")
[ "$(post /api/answer "$answer")" = 204 ] || fail "answer ($call): $(cat "$work/last-post")"
wait_for 'You answered' "$work/events"
wait_for 'Greet by name' "$work/events"
wait_for 'Check the README mentions NAME' "$work/events"
wait_for 'a few files' "$work/events"

state=$(get /api/state)
expect "$state" '"questions": *0' "state (answered)"
expect "$state" '"busy": *0' "state (idle: $state)"
grep -q 'event: patch' "$work/events" || fail "no patches"
journal=$(cat "$work/home/journal.agel")
expect "$journal" 'entry-at' "journal (timestamps)"
expect "$journal" 'friend' "journal (the answer)"
system=$(get '/?surface=system')
expect "$system" 'data-tab="shortcuts"' "system (tabs)"
expect "$system" 'data-timeline' "system (agent timeline)"
expect "$system" 'run started' "system (event log)"
expect "$system" 'data-src="tools"' "system (tool events)"
expect "$system" 'data-src="actions"' "system (UI actions)"
# Review: the original's diff markup (pierre's, in a shadow root), a comment
# written on a line and the review it sends.
printf 'def area(w, h):\n    return w * h\n' > "$work/project/shapes.py"
(cd "$work/project" && git add shapes.py && git -c user.name=Agel -c user.email=agel@example.invalid commit -qm shapes)
printf 'def area(w, h):\n    return w * h * 2\n' > "$work/project/shapes.py"
printf 'an untracked note\n' > "$work/project/notes.txt"
printf '\000\001\002binary' > "$work/project/blob.bin"
# a long file: windowed, its later rows plain until the page asks for colours
i=0; while [ $i -lt 400 ]; do printf 'x%s = %s\n' $i $i; i=$((i+1)); done > "$work/project/long.py"
review=$(get '/?surface=review')
expect "$review" 'template data-window' "review (long file windowed)"
expect "$review" 'data-plain' "review (long file coloured on demand)"
[ "$(post /api/review-lines '{"file": "long.py", "lines": ["390,390"]}')" = 200 ] || fail "review-lines: status"
grep -q 'diffs-token' "$work/last-post" || fail "review-lines: no colours ($(head -c 200 "$work/last-post"))"
rm "$work/project/long.py"
review=$(get '/?surface=review')
expect "$review" 'data-review-jump="notes.txt"' "review (untracked file)"
expect "$review" 'Binary file' "review (binary placeholder)"
expect "$review" 'content-visibility:auto' "review (off-screen files skipped)"
expect "$review" 'class="review-bar ' "review (bar)"
expect "$review" 'review-layout' "review (split or unified)"
expect "$review" '<diffs-container' "review (diff component)"
expect "$review" 'template shadowrootmode="open"' "review (shadow root)"
expect "$review" 'data-diff-type="split"' "review (split by default)"
expect "$review" 'data-line-type="change-addition"' "review (added line)"
expect "$review" '<span data-diff-span="">' "review (word change)"
expect "$review" 'data-review-jump="shapes.py"' "review (file list)"
expect "$(get /diffs.css)" 'data-diffs-header' "review (pierre stylesheet)"
curl -s -N --max-time 600 "$url/events?surface=review" > "$work/review-events" &
rstream=$!
wait_for 'event: hello' "$work/review-events"
rsid=$(grep -A1 'event: hello' "$work/review-events" | sed -n 's/^data: //p' | head -1)
[ "$(post /api/review-write "$(printf '{"stream": "%s", "file": "shapes.py", "start": 2, "end": 2, "side": "new"}' "$rsid")")" = 204 ] || fail "review-write"
wait_for 'data-review-composer' "$work/review-events"
wait_for 'What should change here?' "$work/review-events"
[ "$(post /api/review-line "$(printf '{"stream": "%s", "file": "shapes.py", "start": 2, "end": 2, "side": "new", "text": "Why double it?"}' "$rsid")")" = 204 ] || fail "review-line"
wait_for 'data-review-draft' "$work/review-events"
wait_for '1 comment pending' "$work/review-events"
wait_for 'Send review (1)' "$work/review-events"
[ "$(post /api/review-send "$(printf '{"stream": "%s"}' "$rsid")")" = 204 ] || fail "review-send"
wait_for 'data-review-sent' "$work/review-events"
kill "$rstream" 2>/dev/null; wait "$rstream" 2>/dev/null || true
wait_for 'Review of `uncommitted` (1 comment)' "$work/home/journal.agel"
wait_for 'shapes.py:2` (new)' "$work/home/journal.agel"
wait_for 'return w \* h \* 2' "$work/home/journal.agel"
wait_for 'Why double it?' "$work/home/journal.agel"
echo "web: ok ($(grep -c 'event: patch' "$work/events") patches)"
