#!/bin/sh
# A subagent that hits a rate limit tells its waiting parent which child it
# was, and the chip names provider, model and conversation; a run that fails
# for good and a server notice wait in the Inbox until dismissed; inbox/add
# files a to-do once per key.
#   sh ultimate/tests/pause-held.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/pause-held.sh
set -eu
name=pause-held
. "$(dirname "$0")/lib-web.sh"
start "$here/pause-held/script.agel"
watch
say "Look around."
wait_for ' pause "held" 3 "scripted"' "$j"
page=$(get /)
expect "$page" 'data-pause-held="3"' "the parent's line"
expect "$page" 'hit scripted’s rate limit · Ultimate paused until Play' "its words"
expect "$page" 'Rate limited<span class="max-md:hidden"> · scripted · #3<' "the chip names the conversation"
[ "$(grep -c ' pause "held" ' "$j")" = 1 ] || fail "more than one line for one limit"
post /api/pause '{}'
wait_for 'The scout found it.' "$j"
page=$(get '/?conversation=2')
expect "$page" 'data-steps="1"' "the call's card"
refuse "$page" 'data-active-step' "the call still reads open after the line between"
idle

say "File it."
wait_for 'Filed.' "$j"
[ "$(grep -c '"Water the plants"' "$j" | head -1)" -ge 1 ] || fail "not filed"
[ "$(grep -c ' todo 1 user "Water the plants"' "$j")" = 1 ] || fail "inbox/add did not file"
[ "$(grep -c ' todo 2 ' "$j")" = 0 ] || fail "the same key filed twice"
idle

say "And now fail."
wait_for ' todo 2 user .* "failure"' "$j"
page=$(get '/?surface=inbox&item=failure:2')
expect "$page" '>failure</span>' "the failed run in the Inbox"
expect "$page" 'Dismiss</button>' "Dismiss"
post /api/todo-done '{"id": 2, "done": "yes"}'
refuse "$(get '/?surface=inbox')" 'data-inbox-row="failure:2"' "a dismissed failure"
echo "pause-held: ok"
