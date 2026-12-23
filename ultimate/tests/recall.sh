#!/bin/sh
# Recall, as the original's: nothing below 20% of the window; above it the
# memory a message calls for comes in as one hidden note after the input,
# shows as a chip under the bubble that opens Memory on it, is not recalled
# again while fresh, and the system prompt stays as it was. With classify on
# the question goes to Jev (a local fake here): probability 0.25 and above,
# and the memory tool's query uses it too. A slow Jev leaves the run alone.
#   sh ultimate/tests/recall.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/recall.sh
set -eu
name=recall
. "$(dirname "$0")/lib-web.sh"
fake=""
trap '[ -z "$fake" ] || kill "$fake" 2>/dev/null; cleanup' EXIT
start "$here/recall/script.agel"
say "Remember two things."
wait_for 'Kept.' "$j"
say "How do we deploy the release pages?"
wait_for 'Below the line' "$j"
if grep -q '<recall>' "$j"; then fail "recalled in a fresh context"; fi
idle
stop_server

# ---- above 20%: by shared words
usage() { seq=$(tail -1 "$j" | sed 's/^(\([0-9]*\).*/\1/'); echo "($((seq + 1)) usage 2 $1 10 0 0 100)" >> "$j"; }
usage 60000
start "$here/recall/script.agel"
say "How do we deploy the release pages now?"
wait_for 'saw Project memories: yes' "$j"
page=$(get /)
expect "$page" 'data-recall-memory="deploy-release-pages"' "the chip under the bubble"
expect "$page" 'href="?surface=memory&item=deploy-release-pages"' "the chip's link"
refuse "$page" 'Project memories that may bear' "the hidden note"
expect "$(get '/?surface=memory&item=deploy-release-pages')" 'id="memory-deploy-release-pages" data-shown' "Memory opens on it"
say "Deploy the release pages again please."
wait_for 'Said again.' "$j"
[ "$(grep -c 'note 0 "<recall>' "$j")" = 1 ] || fail "a fresh memory was recalled again"
idle
stop_server

# ---- with Jev
python3 -u "$here/recall/fake-jev.py" "$work/jev.log" > "$work/jev.port" &
fake=$!
wait_for '[0-9]' "$work/jev.port"
printf '{"extensions": {"enable": ["classify"]}, "typesafeBaseUrl": "http://127.0.0.1:%s"}\n' "$(cat "$work/jev.port")" > "$work/user/settings.json"
printf '{"TYPESAFE_API_KEY": "fake-key-for-tests"}\n' > "$work/user/secrets.json"
usage 130000
start "$here/recall/script.agel"
say "Good night."
wait_for 'evening-note \[lesson\]' "$j"
grep -q '"from": *"the user"' "$work/jev.log" || fail "the question lacks the sender"
grep -q '"NONE"' "$work/jev.log" || fail "the question lacks NONE"
expect "$(get /)" 'data-recall-memory="evening-note"' "the memory Jev picked"
say "Look it up."
wait_for 'Looked it up.' "$j"
grep -q 'tool "[^"]*" "memory" "evening-note \[lesson\]' "$j" || fail "the query did not find it through Jev"
grep -q '"query": *"what to do in the evening"' "$work/jev.log" || fail "the query did not reach Jev"
echo "recall: ok"
