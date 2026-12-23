#!/bin/sh
# Codemode looks into Ultimate, as the original's ultimate.*: the system,
# contracts, the catalogue, recorded calls and their tree, bounded lists
# of conversations and entries, search, events and documents; a store that
# keeps a finished script's writes; actions, with the user's own refused;
# another running project, read-only; and one line saying what each script
# did, with credentials left out of what the summary model sees.
#   sh ultimate/tests/introspect.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/introspect.sh
set -eu
name=introspect
. "$(dirname "$0")/lib.sh"
start_web "$here/introspect/script.agel"
say_to 2 "Look around."
wait_for '"Looked around."' "$j"
injournal '"codemode" "scripted" #f' "system"
injournal '"codemode" ".*codemode,.*catchup' "the contracts"
injournal 'extensions/catchup.agel\\n.*(defrecord lineage-seen)' "one contract"
injournal '"codemode" "(\\"debug\\")"' "the catalogue"
injournal '"codemode" "42" #f' "store and load"
injournal '"codemode" "41" #f' "a failed script stores nothing"
injournal '(\\"tool\\" \\"read\\" #f)' "a failed call in the trace"
injournal '(\\"model\\" \\"scripted/\\" #t)' "a model call in the trace"
injournal '"under subagent: scout #3"' "the tree puts the child's work under the call"
injournal '"codemode" "(2)" #f' "conversations with after and limit"
injournal '"codemode" "(\\"Hi.\\")" #f' "entries by kind"
injournal '"codemode" "Say hi.' "search"
injournal '"codemode" "(\\"codemode-store\\")"' "events by name"
injournal ' todo [0-9]* .*"From a script"' "an action"
injournal 'secret-set is a user-only action' "a user-only action"
injournal 'Unknown document: nothing-here. Known: .*choices' "an unknown document"

# ---- the lines
injournal 'codemode-summary 2 "[^"]*" "Looked up the system info" #f' "a fixed line"
injournal 'codemode-summary 2 "[^"]*" "Read the history of #3" #f' "a read with its id"
injournal 'codemode-summary 2 "[^"]*" "Failed: .*nothing-here' "a failed read"
wait_for 'codemode-summary 2 "[^"]*" "Printed a word and read hello.txt" #t' "$j"
page_has '/?conversation=2' '◆ Printed a word and read hello.txt'

# ---- another project
mkdir -p "$work/other"; echo x > "$work/other/x.txt"
( cd "$work/other" && git init -q -b main && git add -A && git commit -qm init )
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "$work/other" --home "$work/home2" \
  --user-dir "$work/user" --provider scripted --script "$here/introspect/script.agel" > "$work/other.out" 2>&1 &
second=$!
trap 'kill $second 2>/dev/null; cleanup' EXIT
wait_for '^Ultimate: http' "$work/other.out"
other=$(sed -n 's/^Ultimate: //p' "$work/other.out" | head -1)
curl -s -H 'Content-Type: application/json' -d '{"text": "Hello over there.", "conversation": 2}' "$other/api/submit"
wait_for 'Hello over there.' "$work/home2/journal.agel"
say_to 2 "Look next door."
wait_for '"Read the other project."' "$j"
injournal "\"codemode\" \"$work/other\" #f" "the other project's system"
injournal '"codemode" "(\\"Hello over there.\\")" #f' "its entries"
injournal 'No running project named nowhere. Running here: ' "an unknown project"
echo "introspect: ok"
