#!/bin/sh
# The sidebar's sections and what sits above the composer, as the
# original's: Landed groups by feature with ×N and the commits summed, five
# rows and "+N more"; Earlier holds landed branches, Concluded the others;
# a branch's summary history on its row. Then a compaction nudge as a bar
# with buttons, built-in automations, the header's timer and the agent that
# opens the context breakdown, the compaction card, and the paused note.
#   sh ultimate/tests/sidebar.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/sidebar.sh
set -eu
name=sidebar
. "$(dirname "$0")/lib-web.sh"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A && git commit -qm init)
start "$here/ext/sidebar-script.agel"
say "One."
wait_for ' landing "[^"]*-0" landed' "$j"
idle
say "Two."
wait_for ' landing "[^"]*-1" landed' "$j"
idle
last=$(sed -n 's/^([0-9]* conv \([0-9]*\) branch.*/\1/p' "$j" | tail -1)
stop_server
seq=$(tail -1 "$j" | sed 's/^(\([0-9]*\).*/\1/')
{ echo "($((seq + 1)) summary 3 \"feature\" \"Parser\")"; echo "($((seq + 2)) summary $last \"feature\" \"Parser\")"
  echo "($((seq + 3)) summary 3 \"summary\" \"Reads one file\")"; echo "($((seq + 4)) summary 3 \"summary\" \"Reads two files\")"; } >> "$j"
go_on ultimate "$(turns 2)" "$here/ext/sidebar-replies.agel"
start "$work/next.agel"
page=$(get '/?surface=agent')
expect "$page" 'data-landed="[0-9a-f]\{7\}"' "a landed row"
expect "$page" '>×2</span>' "two landings of one feature"
expect "$page" '>3 commits</span>' "their commits summed (1 and 2)"
expect "$page" 'Earlier' "Earlier"
expect "$page" 'data-summaries="3"' "the summary history"
expect "$page" 'Reads two files.*Reads one file' "newest first"

# ---- built-ins, the header, the breakdown
watch '?conversation=2'
wait_for 'auto "cleanup"' "$j"
expect "$(get '/?panel=automations')" 'data-automation="night-watch"' "the built-ins in the tab"
expect "$(get '/?panel=automations')" 'data-automation="compaction-nudge"' "the nudge"
expect "$page" 'data-armed="1"' "the header's timer: the cleanup wakes @ultimate"
post /api/auto-open '{"id": "cleanup"}'
wait_for 'set up by Ultimate (built-in)' "$work/events"
post /api/dialog '{"name": "breakdown"}'
wait_for 'data-context-breakdown' "$work/events"
wait_for 'class="ctx-name">instructions' "$work/events"

# ---- the nudge: a bar, not a wake-up; its button sends the text
runs=$(grep -c ' ready 2 #t' "$j")
post /api/auto-op '{"op": "run", "id": "compaction-nudge"}'
wait_for 'data-auto-bar="compaction-nudge"' "$work/events"
[ "$(grep -c ' ready 2 #t' "$j")" = "$runs" ] || fail "the bar woke @ultimate"
expect "$(get '/?surface=agent')" 'Self-improve, then compact' "its button"
post /api/auto-bar '{"conversation": 2, "id": "compaction-nudge", "n": 1}'
wait_for 'user "Compact now."' "$j"
refuse "$(get '/?surface=agent')" 'data-auto-bar=' "the bar after its button"
idle
# an agent's own bar
say "Make a bar."
wait_for 'shows a bar to @ultimate' "$j"
idle
post /api/auto-op '{"op": "run", "id": "A1"}'
expect "$(get '/?surface=agent')" 'Ship it?' "the agent's bar"
post /api/auto-bar '{"conversation": 2, "id": "A1"}'
refuse "$(get '/?surface=agent')" 'data-auto-bar=' "the bar after ×"

# ---- the compaction card
post /api/compact '{"conversation": 2}'
wait_for ' compaction 2 ' "$j"
wait_for ' compacted "Compacted: the entries up to' "$j"
expect "$(get '/?surface=agent')" 'data-compaction="[0-9]*"' "the card"
expect "$(get '/?surface=agent')" 'asked for by you' "its trigger"
expect "$(get '/?surface=agent')" 'The short of it' "the summary"

# ---- paused
post /api/pause '{}'
expect "$(get '/?surface=agent')" 'data-paused-note' "the note under the composer"
expect "$(get '/?surface=agent')" 'your message runs on Play' "its words"
echo "sidebar: ok"
