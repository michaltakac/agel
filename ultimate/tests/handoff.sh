#!/bin/sh
# Messages and memory as the original's: memories with their source, read
# by slug and found by topic, filtered and forgotten on the Memory surface;
# a branch starts from its prompt alone, shown as a Handoff card; its
# answer to a person typing in it and what it sends its starter are notes;
# wake #f leaves a note; conversations.answered wakes once; a subagent in a
# conclude list is skipped; a dismissed card can be answered later; compact
# summarizes and wakes; and one project's @ultimate reaches another's.
#   sh ultimate/tests/handoff.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/handoff.sh
set -eu
name=handoff
. "$(dirname "$0")/lib.sh"
start_web "$here/handoff/script.agel"

say_to 2 "Remember and branch."
wait_for '"The branch reported."' "$j"
injournal 'how-tests-run \[fact\] — Run the tests with sh check.sh (updated .*, from #2/1)\\n\\nThe whole suite takes a minute.' "a memory in full with its source"
injournal 'No memory nope. The index:' "an unknown slug"
[ "$(grep -c 'The whole suite takes a minute' "$j")" -ge 3 ] || fail "the topic search did not find the memory in full"
injournal '"saw how-tests-run: no"' "the branch starts from its prompt alone"
page_has '/?conversation=3' 'data-handoff'
page=$(get '/?conversation=3')
has "$page" 'PROMPTWORD' "the brief on the card"
has "$page" '2 memories it can read on demand' "the memory it can read"

# ---- the Memory surface
page=$(get '/?surface=memory')
has "$page" 'data-filter="#memory-list"' "the filter"
has "$page" 'data-memory="tone"' "a row"
has "$page" 'data-memory-source>from <a class="mention"[^>]*>#2/1' "the source"
post /api/forget '{"slug": "tone"}'
wait_for 'memory 1 ((delete "tone"))' "$j"
hasnt "$(get '/?surface=memory')" 'data-memory="tone"' "a forgotten memory"

# ---- a person typing in the branch
say_to 3 "What do you think?"
wait_for '"Answer to the user."' "$j"
wait_for 'entry-at [0-9]* 2 note 3 "It answered the user in its own conversation (The thing): Answer to the user."' "$j"
injournal 'entry-at [0-9]* 2 note 3 "\[Message from #3 (coordinator)\] FYIWORD"' "a message to the starter as a note"
sleep 1
grep -q '"Waiting."\|when it answers' "$j" && fail "the branch's chat woke @ultimate"

# ---- a note, the one-shot automation, conclude with a subagent
say_to 2 "Wait for it."
wait_for '"Waiting."' "$j"
injournal 'Left a note in #3 (The thing); it reads it with its next input' "wake #f"
injournal 'conversations.answered needs where' "the event needs its conversation"
injournal 'No running project named nowhere' "an unknown project"
injournal 'Concluded nothing; skipped #4 (a subagent of #3): it ends with its parent' "conclude skips a subagent"
say_to 3 "Go on."
wait_for '"saw LATERWORD: yes"' "$j"
wait_for '"Woken by the answer."' "$j"
injournal 'conversations.answered {.*saw LATERWORD: yes' "the wake carries the answer"
say_to 3 "And again."
wait_for '"Again."' "$j"
sleep 2
[ "$(grep -c '2 user "\[automations.fired\] .*conversations.answered' "$j")" = 1 ] || fail "the one-shot fired twice"

# ---- a dismissed card answered later
say_to 2 "Ask me."
wait_for 'data-form=\\*"/api/answer' "$work/events"
call=$(grep -o 'data-form="/api/answer"[^>]*data-arg-call="[^"]*"' "$work/events" | tail -1 | sed 's/.*data-arg-call="//; s/"//')
post /api/dismiss "{\"conversation\": 2, \"call\": \"$call\"}"
wait_for '"Dismissed then."' "$j"
page_has '/?conversation=2' 'data-reopen-card'
post /api/late-answer "{\"conversation\": 2, \"call\": \"$call\", \"a0\": \"Right\", \"note\": \"sorry\"}"
wait_for '"Late answer noted."' "$j"
injournal 'Answer to the card you asked earlier.*1b. Which way?: Right.*Note: sorry' "the late answer"
page_has '/?conversation=2' 'data-late-answer'

# ---- compact
say_to 2 "Compact yourself."
wait_for ' 2 assistant "SUMMARYWORD of everything."' "$j"
injournal 'compaction 2 [0-9]* "SUMMARYWORD of everything."' "the summary"
injournal 'You compacted your context' "the reminder after it"

# ---- another project
mkdir -p "$work/other"; echo x > "$work/other/x.txt"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "$work/other" --home "$work/home2" \
  --user-dir "$work/user" --provider scripted --script "$here/handoff/other.agel" > "$work/other.out" 2>&1 &
second=$!
trap 'kill $second 2>/dev/null; cleanup' EXIT
wait_for '^Ultimate: http' "$work/other.out"
other=$(sed -n 's/^Ultimate: //p' "$work/other.out" | head -1)
curl -s -H 'Content-Type: application/json' -d '{"text": "Tell project.", "conversation": 2}' "$other/api/submit"
wait_for 'Sent to @ultimate of project project (message [0-9]*). It is one-way' "$work/home2/journal.agel"
wait_for 'NEIGHBOURWORD.*\[Message from @ultimate@other on .* (another project' "$j"
[ "$(curl -s -H 'Content-Type: application/json' -d '{"key": "k1", "text": "x", "reply": true, "from": {}}' "$url/api/messages-remote" | grep -c 'takes only one-way messages')" = 1 ] || fail "a reply request was not refused"
a=$(curl -s -H 'Content-Type: application/json' -d '{"key": "k2", "text": "Once", "from": {"project": "p"}}' "$url/api/messages-remote")
b=$(curl -s -H 'Content-Type: application/json' -d '{"key": "k2", "text": "Once", "from": {"project": "p"}}' "$url/api/messages-remote")
[ "$a" = "$b" ] && [ "$(grep -c '2 user "Once"' "$j")" = 1 ] || fail "a repeated key delivered twice"
echo "handoff: ok"
