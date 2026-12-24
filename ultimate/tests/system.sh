#!/bin/sh
# The System surface, as the original's: Agent Lanes as a tree (a branch
# under @ultimate, its scouts under it, folded past three), call ticks with
# the failed ones marked, spawn points and message links; a run opens its
# calls and a call its trace tree; the stream filters by conversation and
# pages past what is shown; agents read stream, lanes, tree and polls with
# the action tool.
#   sh ultimate/tests/system.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/system.sh
set -eu
name=system
. "$(dirname "$0")/lib-web.sh"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A && as_git commit -qm init)
start "$here/system/script.agel"
say "Start the greeting."
wait_for 'The branch reported.' "$j"
idle

# ---- lanes
watch '?surface=system'
page=$(get '/?surface=system')
expect "$page" 'data-depth="0" data-lane="2"' "@ultimate's lane"
expect "$page" 'data-depth="1" data-lane="3" data-parent="2"' "the branch under it"
expect "$page" 'data-depth="2" data-lane="4" data-parent="3"' "the scout under the branch"
expect "$page" 'data-lane="3" data-parent="2" data-spawn="[0-9.]*%"' "where the branch was started"
expect "$page" 'data-tick="failed"' "the failed call's tick"
expect "$page" 'data-links="\[\[2,3,' "the message link"
post /api/sys-toggle "{\"key\": \"$(printf '%s' "$page" | grep -o 'run:2:[0-9]*' | head -1)\"}"
wait_for 'data-run-calls="2"' "$work/events"
call=$(grep -o 'data-arg-key="call:c[^"]*"' "$work/events" | head -1 | sed 's/data-arg-key="//; s/"$//')
post /api/sys-toggle "{\"key\": \"$call\"}"
wait_for 'data-trace="T2\.' "$work/events"
# 20 s of quiet close the runs: the scouts read finished and fold
n=0; until page=$(get '/?surface=system') && printf '%s' "$page" | grep -q '+4 finished'; do n=$((n + 1)); [ $n -lt 80 ] || fail "finished scouts do not fold"; sleep 0.5; done
expect "$page" 'data-folded-under="3" hidden' "the folded scouts"
post /api/sys-window '{"window": "2h"}'
wait_for 'data-arg-window="2h" aria-checked="true"' "$work/events"

# ---- the stream: one conversation, then older rows
: > "$work/events"
post /api/sys-conversation '{"id": 4}'
wait_for 'data-sys-only="4"' "$work/events"
grep 'data-sys-only="4"' "$work/events" | grep -o '<li class="ev.*' > "$work/only"
grep -q 'title="Open #4"' "$work/only" || fail "the filter shows nothing of #4"
if grep -q 'title="Open #3"' "$work/only"; then fail "the filter let #3 through"; fi

# ---- a longer journal: paging, then agents read it; the script names the
# branch's trace
entry=$(awk '/^\([0-9]+ entry(-at [0-9]+)? /{n++} /^\([0-9]+ entry(-at [0-9]+)? 3 user /{print n; exit}' "$j")
stop_server
seq=$(tail -1 "$j" | sed 's/^(\([0-9]*\).*/\1/')
i=1; while [ $i -lt 330 ]; do echo "($((seq + i)) choose \"k$i\" \"v\")"; i=$((i + 1)); done >> "$j"
sed "s/TRACE3/T3.$entry/" "$here/system/script.agel" > "$work/script.agel"
start "$work/script.agel"
page=$(get '/?surface=system')
expect "$page" '>300 shown<' "300 rows"
expect "$page" 'data-sys-older' "Load older"
refuse "$page" 'data-row="e1"' "the journal's first record on the first page"
watch '?surface=system'
post /api/sys-older '{}'
wait_for 'start of the journal' "$work/events"
wait_for 'data-row="e1"' "$work/events"
watch '?conversation=2'
i=0; while [ $i -lt 3 ]; do post /api/choose "{\"key\": \"p$i\", \"value\": \"v\"}"; i=$((i + 1)); done
say "Now read what was recorded."
wait_for 'Stream read' "$j"
grep ' tool ".*" "action" ' "$j" > "$work/actions"
line() { sed -n "$1p" "$work/actions"; }
expect "$(line 1)" '\\"next\\":\\"[0-9]*\.[0-9]*\\"' "stream: the next cursor"
expect "$(line 1)" '\\"head\\"' "stream: the head cursor"
expect "$(line 2)" '\\"ok\\":false' "errors: the failed call"
refuse "$(line 2)" '\\"ok\\":true' "errors: a call that worked"
expect "$(line 3)" '\\"name\\":\\"subagent\\"' "kinds: the subagent call"
refuse "$(line 3)" '\\"conversation\\":2' "kinds: another conversation"
expect "$(line 4)" '\\"parent\\":3' "lanes: the parent"
expect "$(line 4)" '\\"kind\\":\\"message\\"' "lanes: the link"
expect "$(line 5)" '\\"name\\":\\"bash\\"' "tree: the scouts' calls under the subagent call"
expect "$(line 6)" 'Expected limit to be an integer from 1 to 500' "the limit's check"
expect "$(line 7)" '/api/choose' "polls"
expect "$(line 8)" '- system stream' "the list of actions"
echo "system: ok"
