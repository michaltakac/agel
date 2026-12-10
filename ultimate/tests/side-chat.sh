#!/bin/sh
# The side chat, as the original's: a read-only fork on the side-chat
# definition that starts from the source's last exchange, catches up on
# what the source did since, hands a brief off to the source, ends with a
# summary note back to the source when something was left, and carries
# that summary into the next fork.
#   sh ultimate/tests/side-chat.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/side-chat.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-side.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "side-chat: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { n=0; until grep -q -- "$1" "$2" 2>/dev/null; do n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1'"; sleep 0.05; done; }
mkdir -p "$work/project" "$work/user" "$HOME"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4823)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/side-chat/script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
post() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$2" "$url$1"; }
j="$work/home/journal.agel"

# ---- 1. the source answers; a fork starts from that exchange, read-only
post /api/submit '{"text": "How does the cache work?", "mode": "steer"}'
wait_for 'Source answer: the cache is per process.' "$j"
post /api/side '{"text": "Could it be shared?", "conversation": "2"}'
wait_for 'The cache could move to the journal.' "$j"
grep -q 'side 2 3' "$j" || fail "no fork for #2"
grep -q 'new-conv 3 side "side-chat"\|conv 3 side "side-chat"\|"side-chat" "Side chat' "$j" || fail "the fork does not run on the side-chat definition"
grep -q '<source id=\\"2\\"' "$j" || fail "the fork did not start from the source"
grep -q 'write is not one of your tools\|not one of your tools' "$j" || fail "the fork could write"
grep -q 'no conversation or standing agent @nobody' "$j" || fail "a handoff to nobody was not refused"
[ ! -e "$work/project/x.txt" ] || fail "the fork wrote a file"

# ---- 2. the source moves on; the next fork turn catches up, then hands off
post /api/submit '{"text": "Also add a follow-up.", "mode": "steer"}'
wait_for 'Working on the follow-up.' "$j"
post /api/side '{"text": "Let us do it, hand it off.", "conversation": "2"}'
wait_for 'Sent the brief to the source.' "$j"
grep -q '<caught_up source=\\"2\\">' "$j" || fail "no catch-up"
grep -q 'Also add a follow-up.' "$j" || fail "the catch-up lacks the source's turn"
wait_for 'Handoff from the side chat #3' "$j"
wait_for 'Built the thing.' "$j"
page=$(curl -s "$url/?conversation=2&panel=side")
printf '%s' "$page" | grep -c 'caught up' >/dev/null || fail "no caught up line"
printf '%s' "$page" | grep -c 'aria-label="End the side chat"' >/dev/null || fail "no X"

# ---- 3. X: a summary goes back as a note, the fork ends
post /api/side-end '{"conversation": "2"}'
wait_for 'Side chat summary: We also decided to keep the old cache for a week.' "$j"
wait_for 'side-ended 2 3' "$j"

# ---- 4. the next turn is a new fork that carries the summary
post /api/side '{"text": "Where were we?", "conversation": "2"}'
wait_for 'Fresh fork, I remember the summary.' "$j"
grep -q 'side 2 [4-9]' "$j" || fail "no new fork"
grep -q '<previous_side_chat>' "$j" || fail "the summary was not carried forward"
# ---- 5. voice and the window: a spoken turn, Pop out, hide, Dock
post /api/side-say '{"text": "Is the summary right?", "conversation": "2", "spoken": "yes"}'
wait_for 'Yes, spoken turn heard.' "$j"
grep -q '\[spoken\] Is the summary right?' "$j" || fail "the voice turn is not marked spoken"
page=$(curl -s "$url/?conversation=2&panel=side")
printf '%s' "$page" | grep -c '🎙 Is the summary right?' >/dev/null || fail "the spoken turn is not shown as spoken"
printf '%s' "$page" | grep -c 'data-action="side-talk"' >/dev/null || fail "no mic in the side chat"
printf '%s' "$page" | grep -c 'data-side-speak checked' >/dev/null || fail "replies should be spoken by default"
printf '%s' "$page" | grep -c 'data-side-reply="' >/dev/null || fail "replies are not marked for speaking"
printf '%s' "$page" | grep -c 'data-side-float' >/dev/null && fail "the window floats while docked"
printf '%s' "$(curl -s "$url/?conversation=2&surface=inbox")" | grep -c 'data-side-float' >/dev/null || fail "the window does not float on other surfaces"
post /api/side-float '{"mode": "float"}'
page=$(curl -s "$url/?conversation=2")
printf '%s' "$page" | grep -c 'data-side-float' >/dev/null || fail "Pop out did not float the window"
printf '%s' "$page" | grep -c 'data-arg-mode="dock"' >/dev/null || fail "the floating window has no Dock"
post /api/side-toggle '{}'
curl -s "$url/?conversation=2" | grep -c 'data-side-float' >/dev/null && fail "hide did not hide the window"
post /api/side-toggle '{}'
curl -s "$url/?conversation=2" | grep -c 'data-side-float' >/dev/null || fail "open did not bring the window back"
post /api/side-float '{"mode": "dock"}'
curl -s "$url/?conversation=2" | grep -c 'data-side-float' >/dev/null && fail "Dock did not dock the window"
grep -q 'extension render' "$work/out" && fail "an extension failed to render: $(grep 'extension render' "$work/out" | head -2)"
echo "side-chat: ok"
