#!/bin/sh
# Agent definitions, as the original's: a resident one is a standing agent
# in the sidebar under its title, icon and tint, reached as @name, and an
# ordinary row once its file is gone; skills limits the prompt's list; an
# old chapters field is ignored; the Agents tab lists definitions by family
# and the files that do not parse; saving checks, writes a file or an
# overlay holding only what differs, moves between families and deletes.
#   sh ultimate/tests/definitions.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/definitions.sh
set -eu
name=definitions
. "$(dirname "$0")/lib.sh"
a="$work/user/agents"
printf -- '---\nname: oracle\ndescription: Answers questions.\nresident: true\nchapters: whatever\ntitle: "The \\"Oracle\\""\nicon: moon\ntint: teal\nskills: [archive]\ntools: [read, codemode]\n---\nAnswer.\n' > "$a/oracle.md"
printf -- '---\nname: broken\ndescription: x\nisolate: maybe\n---\nBody.\n' > "$a/broken.md"
start_web "$here/subagents/script.agel"
page=$(get /)
has "$page" 'data-resident="oracle"' "the standing agent's row"
has "$page" 'The &quot;Oracle&quot;' "its title"
has "$page" 'data-tint="teal"' "its tint"
injournal 'conv 3 standing "oracle" "@oracle"' "its conversation"
say_to 3 "Hello oracle."
wait_for 'The oracle answers.' "$j"
page_has '/?conversation=3' 'placeholder="Message The &quot;Oracle&quot;…"'
page=$(get '/?conversation=3')
has "$page" ' tools · 1 skills' "its skills"

# ---- the list
post /api/agent-open '{"agent": "", "mode": "new"}'
post /api/agents-list '{}'
wait_for 'data-agent-family="fast"' "$work/events"
wait_for 'data-agent-def="worker"' "$work/events"
wait_for 'broken.md: isolate must be none or worktree' "$work/events"

# ---- save: refused, then written, then changed by an overlay
form='"scope": "user", "summaries": "yes"'
post /api/agent-save "{\"name\": \"bad name\", \"description\": \"d\", \"instructions\": \"i\", $form, \"create\": \"yes\"}"
wait_for 'Not saved: name must be a nonempty identifier' "$work/events"
post /api/agent-save "{\"name\": \"worker\", \"description\": \"d\", \"instructions\": \"i\", $form, \"create\": \"yes\"}"
wait_for 'A definition named worker exists already' "$work/events"
post /api/agent-save "{\"name\": \"helper\", \"description\": \"Helps: a lot\", \"instructions\": \"Help.\", $form, \"create\": \"yes\", \"tools\": \"read, bash\", \"family\": \"tiny\"}"
wait_for 'Saved .*helper.md' "$work/events"
has "$(cat "$a/helper.md")" 'description: "Helps: a lot"' "a quoted value"
has "$(cat "$a/helper.md")" 'tools: \[read, bash\]' "tools"
wait_for 'value="Helps: a lot"' "$work/events"
post /api/agent-save "{\"name\": \"scout\", \"description\": \"Reads and reports; changes nothing.\", \"instructions\": \"Something else.\", $form, \"write\": \"overlay\", \"tools\": \"read, bash, codemode, memory\", \"family\": \"tiny\"}"
wait_for 'An overlay cannot change the instructions it starts with' "$work/events"
[ ! -f "$a/scout.md" ] || fail "a refused save wrote a file"
post /api/agent-move '{"agent": "scout", "family": "fast"}'
post /api/agents-list '{}'
wait_for ' · overlay' "$work/events"
[ "$(cat "$a/scout.md")" = "---
name: scout
addTools: []
family: fast
---" ] || fail "the overlay holds more than the change: $(cat "$a/scout.md")"
post /api/agent-delete '{"agent": "scout", "scope": "user"}'
wait_for 'what it shadowed applies again' "$work/events"
[ ! -f "$a/scout.md" ] || fail "delete left the file"

# ---- the definition goes: the conversation stays, as an ordinary row
rm "$a/broken.md"
post /api/agent-delete '{"agent": "oracle", "scope": "user"}'
wait_for 'resident "oracle" ' "$j"
wait_count 'resident "oracle"' "$j" 2
page=$(get '/?conversation=3')
hasnt "$page" 'data-resident="oracle"' "retired"
has "$page" 'The oracle answers.' "its conversation stays readable"
echo "definitions: ok"
