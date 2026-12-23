#!/bin/sh
# bash beyond run-and-answer, as the original's coding-tools: each commit
# made through it is recorded (an amend with the commit it replaced, a
# fixture repository's not at all) and the repository's own hooks still
# run; an interruptible wait ends on a steering message and may change
# nothing; the × cancels a running command and the run goes on; a
# background command answers at once, reports its exit as an input, stops
# when its conversation is concluded and when Ultimate restarts.
#   sh ultimate/tests/coding-tools.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/coding-tools.sh
set -eu
name=coding-tools
. "$(dirname "$0")/lib.sh"
p="$work/project"
printf '#!/bin/sh\necho "$0" >> "%s/own-hooks"\n' "$work" > "$p/.git/hooks/pre-commit"
cp "$p/.git/hooks/pre-commit" "$p/.git/hooks/post-commit"; chmod +x "$p/.git/hooks/"*
start_web "$here/coding-tools/script.agel"

say_to 2 "Commit."
wait_for '"Committed."' "$j"
[ "$(grep -c ' committed 2 ' "$j")" = 2 ] || fail "expected two recorded commits: $(grep ' committed ' "$j")"
first=$(sed -n 's/.* committed 2 "\([0-9a-f]*\)".*"Add c" .*/\1/p' "$j")
[ -n "$first" ] || fail "the first commit is not recorded"
injournal "committed 2 .* \"$p\" \"main\" \"Add c, amended\" \"$first\"" "the amend names what it replaced"
grep -q 'committed .*Fixture' "$j" && fail "a fixture repository's commit was recorded"
git -C "$p" log -1 --format=%B | grep -q 'Ultimate-Conversation: 2' || fail "no trailer"
git -C "$p/fixture" log -1 --format=%B | grep -q 'Ultimate-Conversation' && fail "a fixture commit was attributed"
[ "$(grep -c 'pre-commit' "$work/own-hooks")" = 2 ] || fail "the repository's own pre-commit did not run"
[ "$(grep -c 'post-commit' "$work/own-hooks")" = 2 ] || fail "the repository's own post-commit did not run"
injournal 'must only wait, but this one changes things (git push)' "an interruptible change refused"
injournal 'read takes a file path; fetch the page' "read of a URL"

say_to 2 "Wait for it."
wait_for 'waiting' "$work/events"
say_to 2 "Never mind."
wait_for '"Heard you."' "$j"
injournal 'waiting.*\[Interrupted by a steering message after .*the run goes on\]" #f' "the wait ended with its output"

say_to 2 "Be slow."
wait_for 'echo slow' "$j"
page_has '/?conversation=2' 'class="bash-cancel"'
call=$(get '/?conversation=2' | grep -o 'data-post="/api/bash-cancel" data-arg-call="[^"]*"' | tail -1 | sed 's/.*call="//; s/"//')
post /api/bash-cancel "{\"call\": \"$call\"}"
wait_for '"Cancelled, fine."' "$j"
injournal 'slow.*\[Cancelled by the user after .*\]" #f' "the cancelled call"

say_to 2 "Serve briefly."
wait_for '"Server started."' "$j"
injournal 'Started in the background: process group [0-9]*' "background start"
wait_for '"It exited."' "$j"
injournal '\[background.ended\] Exit 3 · .*up.*bye' "its end as an input"

say_to 2 "Serve twice."
wait_for '"Both run."' "$j"
wait_for '"Serving."' "$j"
pid() { sed -n "s/.* bg-start \"[^\"]*\" $1 \([0-9]*\) .*/\1/p" "$j" | tail -1; }
branch=$(pid 3); main=$(pid 2)
kill -0 "$branch" 2>/dev/null || fail "the branch's command is not running"
post /api/row-conclude '{"conversation": 3, "confirm": "1"}'
wait_for 'status 3 concluded' "$j"
n=0; while kill -0 "$branch" 2>/dev/null; do n=$((n+1)); [ $n -lt 200 ] || fail "concluding left the command running"; sleep 0.1; done
kill -0 "$main" 2>/dev/null || fail "concluding a branch stopped another conversation's command"
stop_web
start_web "$here/coding-tools/script.agel"
n=0; while kill -0 "$main" 2>/dev/null; do n=$((n+1)); [ $n -lt 200 ] || fail "the restart left the command running"; sleep 0.1; done
injournal 'The restart stopped the background command' "the note after a restart"
echo "coding-tools: ok"
