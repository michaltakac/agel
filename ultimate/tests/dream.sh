#!/bin/sh
# Dream and chapters, under the supervisor: the dream ask opens when its
# automation fires and @ultimate parks a handoff; Start runs the dream
# branch; once it is concluded, Fall asleep… has @ultimate prepare the next
# chapter; Fall asleep switches into it (a restart), where the seed is
# applied once (memory, to-dos, ids that continue) and @ultimate reads the
# first chapter's dream; Back to returns to the first chapter as it was.
#   sh ultimate/tests/dream.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/dream.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-dream.XXXXXX")
sup=""
cleanup() { [ -n "$sup" ] && { pkill -P "$sup" 2>/dev/null; kill "$sup" 2>/dev/null; wait "$sup" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "dream: FAIL: $*"; tail -40 "$work/out"; exit 1; }
expect() { printf '%s' "$1" | grep -q -- "$2" || fail "$3: no '$2'"; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 1200 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$work/clone/extensions" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
for f in $(cat "$root/ultimate/manifest") manifest codemode-lib.agel supervisor.agel ultimate-supervised; do cp "$root/ultimate/$f" "$work/clone/$f"; done
cp -R "$root/ultimate/agents" "$root/ultimate/skills" "$root/ultimate/web" "$work/clone/"
# The dream automation fires at once (a settings automation of the same name).
printf '{"automations": [{"name": "Dream after a pause", "every": 0, "to": "@ultimate", "prompt": "Dream after a pause."}]}' > "$work/user/settings.json"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4813)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" ULTIMATE_CLONE="$work/clone" "$work/clone/ultimate-supervised" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/dream-script.agel" > "$work/out" 2>&1 &
sup=$!
servers() { grep -c '^Ultimate: http' "$work/out" 2>/dev/null || true; }
wait_servers() { n=0; until [ "$(servers)" = "$1" ]; do n=$((n + 1)); [ $n -lt 600 ] || fail "server $1 did not start"; sleep 0.1; done; }
post() { # path json
  code=$(curl -s --max-time 30 -o "$work/last-post" -w '%{http_code}' -H 'Content-Type: application/json' -d "$2" "$url$1")
  case "$code" in 2*) ;; *) fail "POST $1 answered $code: $(cat "$work/last-post")" ;; esac
}
page() { curl -s "$url/?c=2"; }
wait_page() { # pattern
  n=0; until page | grep -q -- "$1"; do n=$((n + 1)); [ $n -lt 300 ] || fail "the page never showed '$1'"; sleep 0.1; done
}
j1="$work/home/journal.agel"

# ---- 1. the ask opens; @ultimate parks its handoff
wait_servers 1
wait_for 'Parked\.' "$j1"
wait_page 'Start dreaming now?'
expect "$(page)" 'parked its handoff' "ask card"
inbox=$(curl -s "$url/?surface=inbox&item=dream:ask")
expect "$inbox" 'data-inbox-row="dream:ask"' "the ask in the Inbox"
expect "$inbox" 'data-post="/api/dream-start"' "the ask's buttons in the Inbox"
grep -q '"handoff" "Review the parser work."' "$j1" || grep -q 'Review the parser work' "$j1" || fail "handoff not kept"
fires=$(grep -c "(fired \"Dream after a pause\"" "$j1" || true)
sleep 2
[ "$(grep -c "(fired \"Dream after a pause\"" "$j1" || true)" = "$fires" ] || fail "the automation fired again while its ask was open"

# ---- 2. Start: the dream branch; 3. concluded: the dream is done
post /api/dream-start '{}'
wait_for 'dream.requested' "$j1"
wait_for 'Concluded the dream' "$j1"
grep -q 'dream-pass subagents' "$j1" || fail "the dream request does not name the dream-pass passes"
[ "$(grep -c 'Pass report:' "$j1")" -ge 6 ] || fail "the six dream-pass passes did not all report"
grep -q 'Dream journal: six passes' "$j1" || fail "no journal from the dream branch"
grep -q 'Decisions:' "$j1" || fail "no Decisions block from the dream branch"
grep -q '"branch" 3' "$j1" || fail "the dream branch was not marked"
wait_page 'The dream is done'
expect "$(page)" 'Fall asleep…' "woke card"

# ---- 4. prepare
post /api/dream-ready '{}'
wait_for 'Prepared\.' "$j1"
wait_page 'Next chapter: parser-polish'
expect "$(page)" 'Errors matter most' "prepared card"

# ---- 5. asleep: seed, switch, restart
post /api/dream-asleep '{}'
wait_servers 2
j2="$work/home/chapters/parser-polish/journal.agel"
wait_for 'Read the dream from the first chapter' "$j2"
wait_for 'Stats read' "$j2"
stats=$(grep '"dream" "Tools (calls' "$j2")
expect "$stats" '- dream: 1, 0' "stats: dream calls"
expect "$stats" 'Never called: ' "stats: unused tools"
expect "$(cat "$j2")" 'Most frequent errors' "stats: errors"
expect "$(cat "$work/home/chapters.json")" '"active":"parser-polish"' "chapters.json"
seed="$work/home/chapters/parser-polish/seed.json"
expect "$(cat "$seed")" '"from":"the-beginning"' "seed"
expect "$(cat "$seed")" 'Finish the parser' "seed to-dos"
grep -q 'id-floor' "$j2" || fail "ids do not continue"
expect "$(cat "$j2")" 'dream.chapter' "morning input"
expect "$(cat "$j2")" 'parser-choice' "memory carried"
expect "$(cat "$j2")" 'Finish the parser' "to-do carried"
expect "$(cat "$j2")" 'Dream journal: six passes' "read across chapters"
# conversation ids continue after the first chapter's (#3 was the dream)
grep -q "(conv 3 " "$j2" && fail "a conversation id was reused"
wait_page 'Good morning: chapter 2, parser-polish'
expect "$(curl -s "$url/")" 'chapter 2 · parser-polish' "status chip"
post /api/dialog '{"name": "chapters"}'
grep -q 'switch-skipped\|skipped: cloud is off' "$j1" || fail "the final backup was not recorded as skipped"

# ---- 6. back to the first chapter, as it was left
before=$(wc -l < "$j1" | tr -d ' ')
post /api/chapter-switch '{"chapter": "the-beginning"}'
wait_servers 3
n=0; until curl -s "$url/" | grep -q 'Concluded the dream\|data-id'; do n=$((n + 1)); [ $n -lt 300 ] || fail "first chapter did not open"; sleep 0.1; done
expect "$(cat "$work/home/chapters.json")" '"active":"the-beginning"' "chapters.json after Back"
curl -s "$url/" | grep -q 'chapter 2 ·' && fail "status chip still names chapter 2"
grep -q 'dream.chapter' "$j1" && fail "the first chapter got a morning input"
wait_for '"step" "asleep"' "$j1"
[ "$(grep -c 'id-floor' "$j2")" = 1 ] || fail "seed applied twice"
echo "dream: ok (3 servers, seed carried, chapter switch both ways, tool stats)"
