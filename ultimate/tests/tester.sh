#!/bin/sh
# The tester, as the original's: test refuses non-test and compound
# commands; a run goes to the background with a log under <home>/tester/,
# an identical request joins it, the result comes as the next input once;
# a pass on the same files is reused; wait blocks until the end; a failure
# lists failing lines; bash refuses tests without a reason and keeps the
# override.
#   sh ultimate/tests/tester.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/tester.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-tester.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "tester: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { n=0; until grep -q -- "$1" "$2" 2>/dev/null; do n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1'"; sleep 0.05; done; }
mkdir -p "$work/project/tests" "$work/user" "$HOME"
printf 'while [ ! -f "%s" ]; do sleep 0.1; done\necho "ok 1 adds"\necho "ok 2 subtracts"\n' "$work/go" > "$work/project/tests/unit-test.sh"
printf 'echo "ok 1 adds"\necho "not ok 2 divides by zero"\necho "FAIL tests/div.test"\nexit 3\n' > "$work/project/tests/fail-test.sh"
(cd "$work/project" && git init -q -b main && git add -A && git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4827)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/tester/script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
post() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$2" "$url$1"; }
j="$work/home/journal.agel"

# ---- 1. refusals, a run, a join, bash refusing tests
post /api/submit '{"text": "Run the tests.", "mode": "steer"}'
wait_for 'Started.' "$j"
# the run ends only once that reply is in, however slow the machine
n=0; until curl -s "$url/api/state" | grep -q '"busy": *0'; do n=$((n + 1)); [ $n -lt 600 ] || fail "still busy"; sleep 0.05; done
touch "$work/go"
grep -q 'test runs test commands only' "$j" || fail "a non-test command was not refused"
grep -q 'test takes one test command alone' "$j" || fail "a compound command was not refused"
grep -q 'Run tests with the test tool: (test' "$j" || fail "bash ran tests without a reason"
grep -q 'Test run 1 started in the background' "$j" || fail "no run"
grep -q 'Joined test run 1, already going' "$j" || fail "the identical request did not join"
wait_for 'tester.result\] Test run 1 passed' "$j"
[ -f "$work/home/tester/run-1.log" ] || fail "no log"
grep -q 'ok 2 subtracts' "$work/home/tester/run-1.log" || fail "the log lacks the output"
wait_for 'Got the result.' "$j"
[ "$(grep -c 'user "\[tester.result\] Test run 1 passed' "$j")" = 1 ] || fail "the result came more than once"

# ---- 2. reuse, wait, a failure
post /api/submit '{"text": "Again.", "mode": "steer"}'
wait_for 'Reused it.' "$j"
grep -q 'Reused: test run 1 passed on these same files' "$j" || fail "the pass was not reused"
post /api/submit '{"text": "The failing one.", "mode": "steer"}'
wait_for 'Waited.' "$j"
grep -q 'The run ended; its result comes as your next input.' "$j" || fail "wait did not wait"
wait_for 'Test run 2 failed' "$j"
grep -q 'exit 3' "$j" || fail "no exit code"
grep -q 'Failing:\\nnot ok 2 divides by zero\\nFAIL tests/div.test' "$j" || fail "no failing lines"

# ---- 3. bash with a reason runs and is kept
post /api/submit '{"text": "Raw output please.", "mode": "steer"}'
wait_for 'Ran it in bash.' "$j"
grep -q 'test-override (2 "ultimate"\|test-override (2 nil' "$j" || fail "no override kept"
grep -q 'checking the raw output' "$j" || fail "the override lacks the reason"

# ---- 4. the override through the action; a checkout's own command
post /api/submit '{"text": "Which overrides?", "mode": "steer"}'
wait_for 'Read them.' "$j"
grep -q 'tool "[^"]*" "action" .*checking the raw output' "$j" || fail "the overrides action"

# ---- 5. tester.select: a pass on an earlier tree, no affected tests since
mkdir -p "$work/project/.ultimate"
printf '#!/bin/sh\nsleep 3\n[ -f only-docs ] && echo "{\\"whole\\": {\\"suites\\": []}, \\"files\\": {\\"unit\\": []}}" && exit 0\necho nonsense\n' > "$work/select.sh"
printf '{"tester.select": "sh %s"}\n' "$work/select.sh" > "$work/user/settings.json"
kill "$pid"; wait "$pid" 2>/dev/null || true
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/tester/script.agel" >> "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not restart"; sleep 0.1; done
touch "$work/project/only-docs"
post /api/submit '{"text": "Docs changed.", "mode": "steer"}'
wait_for 'Reused: no affected tests since [0-9a-f]* (run 1)' "$j"
wait_for 'Docs noted.' "$j"
rm "$work/project/only-docs"; echo x > "$work/project/code.txt"
post /api/submit '{"text": "Code changed.", "mode": "steer"}'
wait_for 'Not reused: the selector `sh .*` failed: it printed nonsense' "$j"
echo "tester: ok"
