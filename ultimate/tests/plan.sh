#!/bin/sh
# The plan ledger, as the original's: epics need numbered acceptance
# criteria; tasks, deps, statuses, met and body/description checks refuse
# what the original refuses; a child reads its coordinator's plan but may
# not edit it; linking a child retitles it with the task; the next input
# gets a plan note listing the open work; the pill shows the newest open
# epic's progress and the card its criteria and tasks.
#   sh ultimate/tests/plan.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/plan.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-plan.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "plan: FAIL: $*"; tail -40 "$work/out"; exit 1; }
wait_for() { n=0; until grep -q -- "$1" "$2" 2>/dev/null; do n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1'"; sleep 0.05; done; }
mkdir -p "$work/project" "$work/user/agents" "$HOME"
printf -- '---\nname: helper\ndescription: A child that reads the plan.\ntools: [read, plan]\n---\nDo the task.\n' > "$work/user/agents/helper.md"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4818)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/plan/script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
post() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$2" "$url$1"; }
j="$work/home/journal.agel"

post /api/submit '{"text": "Plan it.", "mode": "steer"}'
wait_for 'body has no acceptance criteria: list them as a numbered list under a line' "$j"
wait_for 'Created E1 · planning · Greet by name' "$j"
wait_for 'Added E1.1 backlog Change hello.sh · worker' "$j"
wait_for 'deps must identify tasks' "$j"
wait_for 'E1 has 2 acceptance criteria, not 3' "$j"
wait_for 'Invalid status for E1.1: doing' "$j"
wait_for 'body requires an epic key' "$j"
wait_for 'Only conversation 2 edits this plan; report to it instead' "$j"
grep -q 'E1 · planning · Greet by name' "$work/out" || fail "the child could not read the plan"
wait_for 'plan-title 3 "E1.1 · Change hello.sh"' "$j"
wait_for 'Updated E1 · in_progress · Greet by name' "$j"
post /api/submit '{"text": "Next.", "mode": "steer"}'
wait_for 'E1.1 in_progress Change hello.sh child:3' "$j"
page=$(curl -s "$url/?conversation=2")
printf '%s' "$page" | grep -q '<b>E1</b> · 1/1 done\|<b>E1</b> · 0/1 done' || fail "the pill lacks the epic's progress"
printf '%s' "$page" | grep -q 'class="met">✓ hello.sh greets NAME' || fail "the card lacks the confirmed criterion"
printf '%s' "$page" | grep -q 'class="open">○ it defaults to world' || fail "the card lacks the open criterion"
printf '%s' "$page" | grep -q 'Started on it.' || fail "the card lacks the task's last note"
printf '%s' "$page" | grep -q 'Halfway.' || fail "the card lacks the verdict"
child=$(curl -s "$url/?conversation=3")
printf '%s' "$child" | grep -q '<b>E1.1</b> Change hello.sh <span class="muted">↑ #2' || fail "the child's pill lacks its task"
echo "plan: ok"
