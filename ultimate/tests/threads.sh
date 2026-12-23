#!/bin/sh
# Threads (the original's): @ultimate's conversation forked with its whole
# history. The thread reads that history, writes memory and starts branches
# as @ultimate, and hears its branches; the source is not woken and gets
# quiet notes (started, branched, closed); a closed thread's branches report
# to the source. Only standing agents can be forked. The page shows the
# thread under the answer, in the panel and in the sidebar. Then, against
# fakes: the thread's first request starts with the bytes of the source's
# last one under the same cache key (Codex), and forks its Claude Code
# session.
#
#   sh ultimate/tests/threads.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/threads.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-threads.XXXXXX")
pid="" fake=""
stop() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; pid=""; }
trap 'stop; [ -z "$fake" ] || kill $fake 2>/dev/null || true; [ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi" FAKE_CLAUDE_LOG="$work/claude.log"
export PATH="$here/images:$PATH"
fail() { echo "threads: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { n=0; until grep -q -- "$1" "$2" 2>/dev/null; do n=$((n + 1)); [ $n -lt 1800 ] || fail "timed out waiting for '$1'"; sleep 0.1; done; }
mkdir -p "$work/project" "$work/user" "$work/got" "$HOME" "$PI_CODING_AGENT_DIR"
git -C "$work/project" init -q -b main
start() { # home, then options
  home=$1; shift
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  url="http://127.0.0.1:$port"
  AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
    --home "$work/$home" --user-dir "$work/user" "$@" > "$work/out" 2>&1 &
  pid=$!
  j="$work/$home/journal.agel"
  n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 1200 ] || fail "server did not start"; sleep 0.1; done
}
post() { curl -s --max-time 60 -H 'Content-Type: application/json' -d "$2" "$url$1"; }
id_of() { sed -n 's/.*"id":\([0-9]*\).*/\1/p'; }

# ---- 1. scripted: history, powers, notes, closing
start home --provider scripted --script "$here/threads/script.agel"
post /api/submit '{"conversation": 2, "text": "How does the cache work?", "mode": "steer"}'
wait_for 'Main answer: the cache is per process.' "$j"
t=$(post /api/thread-start '{"conversation": 2, "text": "Could it be shared?"}' | id_of)
[ -n "$t" ] || fail "no thread was started"
wait_for 'saw Main answer: the cache is per process.: yes' "$j"
grep -q "entry-at [0-9]* $t assistant \"saw Main" "$j" || fail "the reply is not the thread's"
grep -q "$t system \"\[threads.start\].*You are now a thread of #2" "$j" || fail "the thread was not told what it is"
grep -q " 2 note $t \"Thread #$t · Could it be shared? started;" "$j" || fail "the source has no start note"
wait_for "thread-summary $t \"The cache was explained.\"" "$j"
grep -q "summary $t \"feature\" \"Cache\"" "$j" || fail "no feature tag"
post /api/thread-say "{\"conversation\": $t, \"text\": \"Decide it and build it.\"}"
wait_for 'The thread heard its branch.' "$j"
grep -q 'memory 1 ((add "shared-cache" decision' "$j" || fail "the thread could not write memory"
grep -q " $t report \"#.* finished · Shared cache" "$j" || fail "the branch did not report to the thread"
grep -q " 2 note $t \"Thread #$t · Could it be shared? started branch #[0-9]* · Shared cache" "$j" || fail "the source has no branch note"
[ "$(grep -c 'entry-at [0-9]* 2 assistant' "$j")" = 1 ] || fail "the source was woken"
refused=$(post /api/thread-start "{\"conversation\": $t, \"text\": \"A thread of a thread\"}")
case "$refused" in *'Only @ultimate and standing agents can start threads'*) ;; *) fail "a thread was forked: $refused" ;; esac
page=$(curl -s "$url/?conversation=2&panel=threads"); printf '%s' "$page" > "$work/page"
grep -q "data-thread-row=\"$t\"" "$work/page" || fail "the sidebar does not list the thread"
grep -q "data-thread-link=\"$t\".*[0-9] replies" "$work/page" || fail "the answer does not show its thread"
grep -q 'data-ui="thread-switch"' "$work/page" || fail "the composer has no Thread switch"
curl -s "$url/?conversation=$t" > "$work/page"
grep -q 'Thread context · forked from @ultimate' "$work/page" || fail "no context strip"
grep -q 'The cache was explained.' "$work/page" || fail "the strip lacks the summary"
grep -q 'id="b2"' "$work/page" && fail "the thread's page repeats the source's history"

# a thread from an answer, closed while its branch still works: the branch reports to the source
answer=$(python3 "$here/threads/entry-of.py" "$j" 'Main answer')
t2=$(post /api/thread-start "{\"conversation\": 2, \"at\": $answer, \"text\": \"Try it slowly.\"}" | id_of)
wait_for 'It runs; close me.' "$j"
post /api/thread-close "{\"thread\": $t2}"
grep -q " 2 note $t2 \"Thread #$t2 · Try it slowly. closed; its branches report here from now on" "$j" || fail "the source has no closing note"
touch "$work/project/go"
wait_for ' 2 report "#.* finished · Slow one' "$j"
wait_for 'Main heard the slow branch.' "$j"
curl -s "$url/?conversation=2" > "$work/page"
grep -q "data-thread-row=\"$t2\"" "$work/page" && fail "a closed thread is still in the sidebar"
grep -q ' · closed<' "$work/page" || fail "the answer does not show the thread closed"

# everything is there after a restart
stop
start home --provider scripted --script "$here/threads/script.agel"
post /api/thread-say "{\"conversation\": $t, \"text\": \"Still there?\"}"
wait_for 'saw How does the cache work?: yes' "$j"
stop

# ---- 2. Codex: the same bytes first, the same cache key
python3 "$here/images/fake.py" "$work/got" > "$work/port" 2>/dev/null &
fake=$!
n=0; until [ -s "$work/port" ]; do n=$((n+1)); [ $n -lt 600 ] || fail "no fake service"; sleep 0.05; done
printf '{"codexBaseUrl": "http://127.0.0.1:%s/codex", "summaryModel": "off"}' "$(cat "$work/port")" > "$work/user/settings.json"
printf '{"openai-codex": {"type": "oauth", "access": "t", "refresh": "r", "accountId": "a", "expires": 9999999999999}}' > "$PI_CODING_AGENT_DIR/auth.json"
start codex --provider codex --model gpt-6.1-sol
post /api/submit '{"conversation": 2, "text": "Look at the picture.", "mode": "steer"}'
wait_for 'assistant "Done\.' "$j"
post /api/thread-start '{"conversation": 2, "text": "And the frame?"}' > /dev/null
n=0; until [ "$(grep -c 'assistant "Done\.' "$j")" -ge 2 ]; do n=$((n+1)); [ $n -lt 1800 ] || fail "the thread did not answer"; sleep 0.1; done
python3 "$here/threads/same-prefix.py" "$work/got/codex-2.json" "$work/got/codex-3.json" || fail "the thread's request does not start as its source's"
stop

# ---- 3. Claude Code: the source's session is forked
rm -f "$work/claude.log"; printf '{"summaryModel": "off"}' > "$work/user/settings.json"
start claude --provider claude-code --model opus
post /api/submit '{"conversation": 2, "text": "Look at the picture.", "mode": "steer"}'
wait_for 'assistant "Done\.' "$j"
sid=$(sed -n 's/.*"--session-id", "\([0-9a-f-]*\)".*/\1/p' "$work/claude.log" | head -1)
post /api/thread-start '{"conversation": 2, "text": "And the frame?"}' > /dev/null
wait_for '"--fork-session"' "$work/claude.log"
grep -q "\"--resume\", \"$sid\", \"--fork-session\", \"--session-id\"" "$work/claude.log" || fail "the thread did not fork the source's session"
wait_for 'You are now a thread of #2' "$work/claude.log"
grep '"type":"user"' "$work/claude.log" | tail -1 | grep -q 'Look at the picture' && fail "the forked session was sent its history again"
echo "threads: ok"
