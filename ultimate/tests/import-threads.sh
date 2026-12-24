#!/bin/sh
# import-durable keeps a thread's context: the original stores a thread as
# a fork whose history belongs to its source (document conversations.thread
# {source, at}); the import gives it the source's conversation up to the
# fork, not what came after, and then its own entries.
#   sh ultimate/tests/import-threads.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/import-threads.sh
set -eu
name=import-threads
. "$(dirname "$0")/lib.sh"
printf '(ultimate "FIRSTANSWER" "SECONDANSWER" "@saw:FIRSTANSWER")\n' > "$work/script.agel"
run "$work/script.agel" --input "Turn A" --input "Turn B"
db="$work/state.sqlite"
AGEL_HOST="$host" "$root/ultimate/ultimate" export-durable "$db" --project "$work/project" --home "$work/home" \
  --user-dir "$work/user" --script "$work/script.agel" > "$work/out.txt" 2>&1 || fail "export"
q() { sqlite3 "$db" "$1"; }
standing=$(q "select conversation_id from entries where record like '%FIRSTANSWER%' limit 1")
at=$(q "select id from entries where record like '%FIRSTANSWER%' limit 1")
[ -n "$standing" ] && [ -n "$at" ] || fail "nothing exported"
q "insert into conversations values (9000, null, null, '{}');
insert into documents values (9001, 'conversations.thread', 0, '', 'conversation', 9000, 1, null, '{}');
insert into document_revisions values (9001, 1, 'base', 1, '{\"source\": $standing, \"at\": $at, \"root\": $standing}');
insert into entries values (9002, 9000, null, 1, '{\"kind\": \"pi.user\", \"model\": [{\"role\": \"user\", \"content\": \"THREADQUESTION\", \"timestamp\": 5}]}');"
AGEL_HOST="$host" "$root/ultimate/ultimate" import-durable "$db" --project "$work/project" --home "$work/home2" \
  --user-dir "$work/user" --script "$work/script.agel" > "$work/out.txt" 2>&1 || fail "import"
j="$work/home2/journal.agel"
injournal 'conv 3 branch "ultimate" "Thread of #' "the thread"
line=$(grep ' 3 history ' "$j") || fail "the thread has no history"
has "$line" 'FIRSTANSWER' "the source up to the fork"
hasnt "$line" 'SECONDANSWER' "what came after the fork"
[ "$(grep -n ' 3 history ' "$j" | cut -d: -f1)" -lt "$(grep -n THREADQUESTION "$j" | cut -d: -f1)" ] || fail "the history came after the thread's own entries"
echo "import-threads: ok"
