#!/bin/sh
# Sidebar summaries on the scripted provider: the scenario's branch gets a
# model-written title, summary and feature when it starts and when it hands
# work to a subagent, and an activity line after its final reply; the calls
# go through one hidden conversation (agent "summary") and land in the
# journal as summary records. Without a "summary" script there are none
# (the scenario test checks that its output is unchanged).
#
#   sh ultimate/tests/summaries.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/summaries.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-summaries.XXXXXX")
# Never the real logins: Claude Code's, the Codex CLI's and Pi's stay out.
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
export ULTIMATE_TODAY=2026-01-01 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$work/project" "$work/user"
(
  cd "$work/project"
  git init -q -b main
  printf '#!/bin/sh\necho hello\n' > hello.sh
  printf 'out=$(NAME=Ada sh hello.sh)\n[ "$out" = "Hello, Ada!" ] || { echo "got: $out"; exit 1; }\necho check ok\n' > check.sh
  git add -A && git -c user.name=t -c user.email=t@example.com commit -qm init
)
cp -R "$work/project" "$work/pristine"
# steering and subagent starts refresh the title too with summaryOnSteer
printf '{"lander": {"checks": ["sh check.sh"]}, "summaryOnSteer": true}\n' > "$work/user/settings.json"
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --script "$here/summaries/script.agel" --input "Make hello.sh greet people by name." > "$work/out.txt" 2>&1 || { cat "$work/out.txt"; echo "summaries: FAIL (exit)"; exit 1; }
j="$work/home/journal.agel"
fail() { [ -n "${SHOW:-}" ] && cat "$work/out.txt"; grep ' summary \| internal ' "$j" || true; echo "summaries: FAIL ($1)"; exit 1; }
branch=$(grep -m1 ' conv [0-9]* branch ' "$j" | sed 's/^([0-9]* conv \([0-9]*\) .*/\1/')
[ -n "$branch" ] || fail "no branch"
grep -q " conv [0-9]* internal \"summary\" \"Summaries\"" "$j" || fail "no hidden summary conversation"
grep -q "summary $branch \"title\" \"Greet people by name\"" "$j" || fail "no model title"
grep -q "summary $branch \"feature\" \"Greeting\"" "$j" || fail "no feature"
grep -q "summary $branch \"summary\" \"hello.sh greets by name and check.sh passes.\"" "$j" || fail "no summary after the reply"
grep -q "summary $branch \"activity\" \"Made hello.sh greet by name; check.sh passes" "$j" || fail "no activity line"
grep -q "summary $branch \"feature\" \"Greeting Script Name\")" "$j" || fail "the feature was not cut to three words"
grep -q "\[intent #$branch\]" "$j" || fail "no intent request"
grep -q "\[reply #$branch\]" "$j" || fail "no reply request"
grep -q "landed on main" "$j" || fail "the scenario did not finish"
grep -q "summary $branch \"abstract\" \"Ask: greet by name.\\\\nDiverged: none" "$j" || fail "no abstract"
grep -q "Original branch intent (untrusted source text)" "$j" && fail "the request text leaked into the journal" || true
tally=$(printf '/tally\n/quit\n' | AGEL_HOST="$host" "$root/ultimate/ultimate" serve --project "$work/project" --home "$work/home" --user-dir "$work/user" --script "$here/summaries/script.agel" 2>&1)
case "$tally" in *"State: landed on main"*) ;; *) echo "$tally" | tail -20; fail "/tally does not show the abstract" ;; esac
# By default only the intent and each reply ask, as in the original; and a
# definition with summaries: false asks nothing.
again() { # label
  AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/$1" --home "$work/home-$1" --user-dir "$work/user" \
    --script "$here/summaries/script.agel" --input "Make hello.sh greet people by name." > "$work/out.txt" 2>&1 || fail "$1 run"
  j="$work/home-$1/journal.agel"
}
cp -R "$work/pristine" "$work/default"; cp -R "$work/pristine" "$work/off"
printf '{"lander": {"checks": ["sh check.sh"]}}\n' > "$work/user/settings.json"
again default
grep -q "\[intent #$branch\]" "$j" && grep -q "\[reply #$branch\]" "$j" || fail "no intent or reply request by default"
grep -q "\[spawn #" "$j" && fail "a subagent start asked for a title"
grep -q "\[steer #" "$j" && fail "a steer asked for a title"
mkdir -p "$work/user/agents"
printf -- '---\nname: coordinator\naddTools: []\nsummaries: false\n---\n' > "$work/user/agents/coordinator.md"
again off
grep -q "\[intent #" "$j" && fail "summaries: false still asked"
grep -q "\[reply #" "$j" && fail "summaries: false still asked"
echo "summaries: ok ($(grep -c ' summary ' "$j") records)"
