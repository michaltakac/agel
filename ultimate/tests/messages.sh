#!/bin/sh
# Messages and subagent control (the original's messages and subagents):
# background children, list, wait, stop, the message tool's refusals (the
# user, itself, an unknown standing agent, a subagent messaging anyone but
# its parent) and a message that reopens a stopped child, whose answer
# comes back through wait.
#
#   sh ultimate/tests/messages.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/messages.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-messages.XXXXXX")
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME" "$work/project" "$work/user/agents"
printf -- '---\nname: chatty\ndescription: A scout that may message.\ntools: [read, message]\n---\nRead and answer.\n' > "$work/user/agents/chatty.md"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
fail() { echo "messages: FAIL: $*"; echo "--- output"; cat "$work/out.txt"; exit 1; }
export GIT_AUTHOR_NAME=Agel GIT_AUTHOR_EMAIL=agel@example.invalid
export GIT_COMMITTER_NAME=Agel GIT_COMMITTER_EMAIL=agel@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
echo hi > "$work/project/hello.txt"
( cd "$work/project" && git init -q -b main && git add -A && git commit -qm init )
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --script "$here/messages/script.agel" --input "Read hello.txt with a scout." \
  > "$work/out.txt" 2>&1 || fail "run failed"
journal=$(cat "$work/home/journal.agel")
expect() { printf '%s' "$journal" | grep -q -- "$1" || fail "$2: no '$1' in the journal"; }
expect "Started subagent #3 (chatty) in the background" "background start"
expect "#3 · chatty · " "list shows the chatty scout"
expect "#4 · worker · " "list shows the worker"
expect "agents reach the user only in their own conversation" "message to the user refused"
expect "a conversation cannot message itself" "self-message refused"
expect "no standing agent @nobody" "unknown standing agent"
expect "#1 is not one of your subagents" "subagent message to a stranger"
expect "Sent to #2 (@ultimate)" "subagent messages its parent"
expect "a subagent may message only its parent, #2" "subagent to a peer refused"
expect "\\[Message from #3 (chatty)\\]" "sender line on the message"
expect "Subagent #3 (chatty) answered:.*hello.txt says hi" "wait returns the answer"
expect "Stopped #4" "stop"
expect "Sent to #4 (Wait for instructions.)" "message to the stopped child"
expect "Subagent #4 (worker) answered:.*done" "the reopened child answers"
echo "messages: ok"
