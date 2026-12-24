#!/bin/sh
# The Tasks tab and the status line, as the original's. Tasks: the running
# conversations as a tree with their tool, a message being delivered and who
# waits on whom, scheduled automations, Recent with ×N folding. Status line:
# the open-messages count and its list, the git branch, the context meter's
# warning and error colours, usage per model and tool, each message's
# context, cost and turn, and the rate over the last ten seconds.
#   sh ultimate/tests/tasks.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/tasks.sh
set -eu
name=tasks
. "$(dirname "$0")/lib-web.sh"
(cd "$work/project" && git init -q -b trunk && echo hi > a.txt && git add -A && as_git commit -qm init)
start "$here/tasks/script.agel"
watch '?panel=tasks'
say "Start it."
wait_for 'It runs\.' "$j"
[ -f "$work/project/started" ] || wait_for 'scout' "$j"
n=0; until [ -f "$work/project/started" ]; do n=$((n + 1)); [ $n -lt 600 ] || fail "the scout did not start"; sleep 0.05; done

# ---- tasks while the scout works
page=$(get '/?panel=tasks')
expect "$page" 'data-task-group="running"' "Running"
expect "$page" 'data-task-conversation="3" style="padding-left:0px"' "the branch"
expect "$page" 'data-task-conversation="4" style="padding-left:28px"\|data-task-conversation="4" style="padding-left:14px"' "the scout under it"
expect "$page" '>bash</span>' "the running tool"
expect "$page" 'data-task-group="messages"' "Messages"
expect "$page" '>Delivering to</span>' "the queued message"
expect "$page" 'And add a farewell' "its opening words"
expect "$page" '>Waiting on</span>' "@ultimate waits on the branch"
expect "$page" '>Waiting on subagent</span>' "the branch waits on its scout"
expect "$page" 'data-task-group="scheduled"' "Scheduled"
expect "$page" '>Nightly</span>' "the automation"
expect "$page" '>in [0-9]*[dhm]' "when it wakes"
expect "$page" 'title="tool ' "the raw kind on hover"
# ---- the composer's open messages
expect "$page" 'data-open-messages' "the open-messages count"
expect "$page" '1 waiting · 1 delivering' "what it counts"
post /api/dialog '{"name": "open-messages"}'
wait_for 'data-popover="open-messages"' "$work/events"
touch "$work/project/go"
wait_for 'The branch reported.' "$j"
idle
post /api/tasks-fold '{"key": "tasks-recent"}'
page=$(get '/?panel=tasks')
expect "$page" 'data-recent-call=' "Recent"
expect "$page" '>×[2-9]</span>' "successes of one name fold"
refuse "$page" 'data-task-group="running"' "still running"

# ---- the status line
expect "$page" 'data-git-branch="trunk"' "the git branch"
stop_server
# the provider's report for @ultimate's last reply, where it would stand
used() { awk -v u="$1" '{ line[NR] = $0 } /^\([0-9]+ entry-at [0-9]+ 2 assistant /{ at = NR } END { for (i = 1; i <= NR; i++) { print line[i]; if (i == at) print u } }' "$j" > "$work/j" && mv "$work/j" "$j"; }
used "(1 usage 2 1000 500 150000 0 12000)"
start "$here/tasks/script.agel"
page=$(get '/')
expect "$page" 'data-context-meter="warning"' "amber above 70 %"
expect "$page" 'title="151,000 of 200,000 tokens in context"' "the exact context"
expect "$page" 'default model  ↑151.0k ↓500 ' "usage per model"
expect "$page" 'tool branch  ×1' "usage per tool"
expect "$page" 'CH99.3%' "the cache hit rate"
expect "$page" 'data-message-usage="[0-9]*" class="min-w-0 truncate"' "a response's usage"
expect "$page" '75.5% ctx · \$0.012' "its context and cost"
expect "$page" 'class="sl-input-usage" title="Sent into a context of 151,000' "an input's context"
refuse "$page" '(sub)' "the subscription mark on the scripted provider"
stop_server
sed 's/usage 2 1000 500 150000/usage 2 1000 500 190000/' "$j" > "$work/j" && mv "$work/j" "$j"
start "$here/tasks/script.agel"
expect "$(get /)" 'data-context-meter="error"' "red above 90 %"
expect "$(get /)" 'over the last 10 seconds' "the rate's window"
echo "tasks: ok"
