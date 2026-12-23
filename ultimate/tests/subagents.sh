#!/bin/sh
# Agents made on the fly and history forks, as the original's subagents: a
# label, family, tools and instructions make an agent from the call (tools
# from the parent's, never subagent; a worktree when it may write); fork
# gives a child the parent's history; a named agent takes a label, model
# and isolate over its definition; bad starts say why and make no child.
#   sh ultimate/tests/subagents.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/subagents.sh
set -eu
name=subagents
. "$(dirname "$0")/lib.sh"
printf '{"modelFamilies": {"families": {"fast": {"model": "scripted/fast-model"}}}}' > "$work/user/settings.json"
run "$here/subagents/script.agel" --input "First." --input "Now delegate."
out=$(cat "$work/out.txt")
has "$out" 'Subagent #3 (fixer) answered:' "on the fly, foreground"
has "$out" 'edit is not one of your tools' "only the tools it was given"
injournal 'conv 3 subagent "~fixer"' "the agent of the child"
injournal 'choose "model:3" "scripted/fast-model"' "its family's model"
injournal 'choose "effort:3" "high"' "its thinking"
injournal 'subagent-run 3 (agel-map .*"adhoc" #t' "the run record"
injournal 'Be brief.' "its instructions"
grep -q 'workspace 3 ' "$j" && fail "a read-only agent got a worktree"
has "$out" 'Started subagent #4 (writer) in the background' "on the fly, background"
injournal 'workspace 4 .*worktrees/4' "a writing agent works in a worktree"
has "$out" 'Subagent #4 (writer) answered:' "wait on the background child"
has "$out" 'saw PELICAN: yes' "a fork carries the parent's history"
has "$out" 'saw PELICAN: no' "a fresh child does not"
injournal 'entry 5 history 2 ' "the history entry"
has "$out" '#5 · historian · ' "the label in list"
has "$out" 'No login for claude-code/opus (family design). Usable families: .*fast (scripted/fast-model)' "a family without a login"
has "$out" 'Unknown family: nope. Families: default, review' "an unknown family"
has "$out" "needs workspace, which this agent lacks" "a tool the parent lacks"
has "$out" 'an agent made on the fly never gets subagent' "never subagent"
has "$out" 'scout brings its own instructions and tools' "instructions with a named agent"
has "$out" 'Pass agent: one of .*coordinator' "neither agent nor label"
injournal 'choose "model:7" "scripted/pinned"' "a model over a definition"
[ "$(grep -c ' conv [0-9]* subagent ' "$j")" = 5 ] || fail "a refused start made a child"
echo "subagents: ok"
