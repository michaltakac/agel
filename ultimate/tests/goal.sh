#!/bin/sh
# Hands-off goals, as the original's: @ultimate proposes a goal and the
# user starts it from the card; criteria, decisions, failed tries (blocked
# after three), met, pause and resume; a goal note with @ultimate's input
# when it changed; a reminder automation that pauses with the goal and goes
# with it; finish writes the report.
#   sh ultimate/tests/goal.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/goal.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-goal.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "goal: FAIL: $*"; tail -40 "$work/out"; exit 1; }
wait_for() { n=0; until grep -q -- "$1" "$2" 2>/dev/null; do n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1'"; sleep 0.05; done; }
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4819)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/goal/script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
post() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$2" "$url$1"; }
j="$work/home/journal.agel"

# ---- 1. a proposal; the goal tool refuses work without an open goal
post /api/submit '{"text": "What should I hand off?", "mode": "steer"}'
wait_for 'There is no open goal; ask the user as usual.' "$j"
wait_for 'Proposed.' "$j"
page=$(curl -s "$url/?conversation=2")
printf '%s' "$page" | grep -q 'Start this goal' || fail "the proposal card lacks Start"
proposal=$(printf '%s' "$page" | sed -n 's/.*data-arg-proposal="\([^"]*\)".*/\1/p' | head -1)
[ -n "$proposal" ] || fail "no proposal id on the card"

# ---- 2. start it from the card: the reminder, the note, the criteria
post /api/goal-start "{\"text\": \"Get hello.sh greeting by name.\", \"proposal\": \"$proposal\"}"
wait_for '\[goal.started\] Goal 1: Get hello.sh greeting by name.' "$j"
wait_for '"name" "Goal reminder · goal 1"' "$j"
wait_for 'No criteria yet: write what done means' "$j"
wait_for 'Paused, waiting on the user\|Paused.' "$j"
grep -q 'Criterion 2: blocked; go on with the others' "$j" || fail "three failed tries did not block"
grep -q 'Recorded decision 1' "$j" || fail "decide"
grep -q 'auto "A1" .*"enabled" #f' "$j" || fail "the reminder did not pause with the goal"
page=$(curl -s "$url/?conversation=2")
printf '%s' "$page" | grep -q 'You started it as goal 1' || { fail "the card does not say it started"; }
printf '%s' "$page" | grep -q '◎ Hands-off' || fail "no Hands-off mark"
post /api/dialog '{"name": "goal"}'

# ---- 3. resume and finish: the note shows the criteria, the report is written
post /api/submit '{"text": "Go on.", "mode": "steer"}'
wait_for '1. \[met\] hello.sh greets NAME' "$j"
grep -q '2. \[blocked, 3 failed\] README says so' "$j" || fail "the note lacks the blocked criterion"
wait_for 'Goal 1 report · met' "$j"
wait_for 'auto-drop "A1"' "$j"
grep -q 'Which default? → world (it matches the old output) · #2' "$j" || fail "the report lacks the decision"
curl -s "$url/api/status" | grep -q '"goal":null' || fail "the goal is still open"
printf '%s' "$(curl -s "$url/?conversation=2")" | grep -q 'data-goal-report="1"' || fail "no report card"

# ---- 4. the ledger of a branch: tasks, checks, a worker that reads it
post /api/submit '{"text": "Ship the greeting.", "mode": "steer"}'
wait_for 'One criterion is left.' "$j"
grep -q 'Goal 1 is still open; finish or end it first' "$j" || fail "a second goal opened"
grep -q 'Task 2: Review it (todo)' "$j" || fail "no second task"
grep -q 'No task 9; there are 2' "$j" || fail "a missing task was updated"
grep -q 'status must be one of todo, in_progress, done, blocked, canceled' "$j" || fail "a bad status was taken"
grep -q 'pause is only for a hands-off goal' "$j" || fail "a branch paused its goal"
grep -q 'Only @ultimate proposes a hands-off goal' "$j" || fail "a branch proposed a goal"
grep -q 'tool "[^"]*" "goal" "Goal 1 of #3: Greet by name' "$j" || fail "the worker did not read its coordinator's goal"
grep -q 'No goal is open in this conversation; start one with' "$j" || fail "the worker edited it"
page=$(curl -s "$url/?conversation=3")
printf '%s' "$page" | grep -q 'data-goal-pill="1"' || fail "no goal pill"
printf '%s' "$page" | grep -q 'Goal 1 · 1/2 · Greet by name' || fail "the pill lacks the progress"
post /api/submit '{"text": "Go on.", "conversation": 3, "mode": "steer"}'
wait_for 'Goal 1 finished: met.' "$j"
grep -q '1. \[done\] Write it (#4)' "$j" || fail "the note lacks the linked task"
wait_for 'No goal is open here or in the conversations that own this one' "$j"
printf '%s' "$(curl -s "$url/?conversation=3")" | grep -q 'data-goal-pill' && fail "the pill stayed after the goal ended"
echo "goal: ok"
