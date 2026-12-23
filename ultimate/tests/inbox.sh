#!/bin/sh
# The Inbox and its cards, as the original's: questions, the user's to-dos,
# notices and failed runs in one list with a filter; picks and notes kept as
# drafts across a restart; @ultimate settles a card for the user; a
# dismissed card answered later; history folded below; the to-do tool's
# owner, update, limits and note; card numbers for links; the count for the
# app icon; toasts with levels, only to the page that acted.
#   sh ultimate/tests/inbox.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/inbox.sh
set -eu
name=inbox
. "$(dirname "$0")/lib-web.sh"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A && as_git commit -qm init)
start "$here/inbox/script.agel"
watch
say "Start."
wait_for 'Asked.' "$j"
grep -q 'Added to-do #1' "$j" || fail "add"
grep -q 'Added to-do #2' "$j" || fail "add for the user"
grep -q 'To-do #1 updated' "$j" || fail "update"
grep -q 'a to-do is at most 300 characters; this one has 301' "$j" || fail "the 300 character limit"
grep -q 'no to-do #9' "$j" || fail "done on a missing to-do"
wait_for 'todo is not one of your tools' "$j"
n=0; until get /api/state | grep -q '"questions": *1'; do n=$((n + 1)); [ $n -lt 600 ] || fail "no question"; sleep 0.05; done

# ---- the list and its filter
page=$(get '/?surface=inbox')
expect "$page" 'Waiting on you · <span class="[^"]*">2</span>' "a question and the user's to-do"
expect "$page" 'data-inbox-row="todo:2"' "the user's to-do"
refuse "$page" 'data-inbox-row="todo:1"' "@ultimate's to-do under For you"
expect "$page" '>preview</span>' "the preview tag"
key=$(printf '%s' "$page" | grep -o 'data-inbox-row="q:[^"]*"' | head -1 | sed 's/data-inbox-row="//; s/"$//')
page=$(get "/?surface=inbox&item=$key")
expect "$page" 'href="http://127.0.0.1:4321/demo" target="_blank"' "Open preview"
expect "$page" 'id="inbox-count" hidden data-count="2"' "the count for the app icon"
card=$(printf '%s' "$page" | grep -o '<span>card [0-9]*' | head -1 | sed 's/.*card //')
[ -n "$card" ] || fail "the card has no number"
expect "$page" "data-cards=\"{&quot;$card&quot;:" "the card for links"
post /api/inbox-filter '{"value": "todos"}'
expect "$(get '/?surface=inbox')" 'data-inbox-row="todo:1"' "@ultimate's to-do under To-dos"
post /api/inbox-filter '{"value": "you"}'
expect "$(get '/')" 'data-inbox-todos' "the To-dos panel's Inbox row"

# ---- a draft survives a restart
call=$(printf '%s' "$page" | grep -o 'data-arg-call="[^"]*"' | head -1 | sed 's/data-arg-call="//; s/"$//')
post /api/card-draft "{\"conversation\": 3, \"call\": \"$call\", \"a0\": \"Blue\", \"note\": \"not too dark\"}"
wait_for ' draft "' "$j"
stop_server
sed "s/CARD/$card/" "$here/inbox/script.agel" > "$work/script.agel"
start "$work/script.agel"
n=0; until get /api/state | grep -q '"questions": *1'; do n=$((n + 1)); [ $n -lt 600 ] || fail "the question did not reopen"; sleep 0.05; done
page=$(get "/?surface=inbox&item=$key")
expect "$page" 'value="Blue" checked' "the kept pick"
expect "$page" 'not too dark</textarea>' "the kept note"

# ---- @ultimate settles it from the user's words
watch
say "For the colour: green, and tell them to keep it light."
wait_for 'Settled it.' "$j"
wait_for 'answered for the user, from what they said' "$j"
grep -q '1b. Which colour?: Green' "$j" || fail "the settled answer"
wait_for 'Second card.\|Which size' "$j"
expect "$(get '/?conversation=3')" '@ultimate answered for you' "the settled card"

# ---- dismiss, then answer later
n=0; until get /api/state | grep -q '"questions": *1'; do n=$((n + 1)); [ $n -lt 600 ] || fail "no second question"; sleep 0.05; done
call2=$(get '/?surface=inbox' | grep -o 'data-inbox-row="q:[^"]*"' | head -1 | sed 's/data-inbox-row="q://; s/"$//')
post /api/dismiss "{\"call\": \"$call2\"}"
wait_for 'Dismissed, moving on.' "$j"
post /api/inbox-fold '{"key": "dismissed"}'
post /api/view "{\"surface\": \"inbox\", \"item\": \"a:$call2\"}"
wait_for 'You dismissed this card' "$work/events"
wait_for 'data-inbox-history="answered"' "$work/events"
post /api/answer-late "{\"conversation\": 3, \"call\": \"$call2\", \"a0\": \"12\"}"
wait_for 'My later answer to card [0-9]*, which I had dismissed:\\n\\n1: 12' "$j"
wait_for 'Twelve it is.' "$j"

# ---- to-dos: done moves to history, the note tells @ultimate
post /api/todo-done '{"id": 2, "done": "yes"}'
post /api/inbox-fold '{"key": "completed"}'
page=$(get '/?surface=inbox')
expect "$page" 'Completed to-dos <span class="[^"]*">1<' "completed to-dos"
expect "$page" 'Nothing waits on you' "zero"
expect "$(get '/?surface=agent')" 'class="todos-done"' "done ones folded in the panel"
say "Anything open?"
wait_for 'saw #1 \[ \] Check the README twice: yes' "$j"
expect "$(grep 'note 0 "<todos>' "$j" | tail -1)" 'Open to-dos' "the to-dos note"
refuse "$(grep 'note 0 "<todos>' "$j" | tail -1)" 'Buy milk' "a done one in the note"

# ---- toasts: a level, to the acting page only
: > "$work/events"
post /api/pause-autoplay '{"on": "1", "minutes": "0"}'
wait_for '^data: toast warning' "$work/events"
echo "inbox: ok"
