#!/bin/sh
# The Diff tab and the compact transcript, as the original's: a branch's
# changes against its target with untracked files, grouped into code, tests
# and Markdown; images before and after; comments kept as drafts and sent
# as one review; the landed range afterwards; no tab without a worktree.
# Tool calls fold in a branch too, naming the active step, with a line from
# the summary model scrubbed of credentials.
#   sh ultimate/tests/diff.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/diff.sh
set -eu
name=diff
. "$(dirname "$0")/lib-web.sh"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==' | base64 -d > "$work/project/dot.png"
printf 'one\ntwo\nthree\n' > "$work/project/list.txt"
(cd "$work/project" && git init -q -b main && git add -A && git commit -qm init)
start "$here/diff/script.agel"
refuse "$(get '/?conversation=2')" 'data-arg-tab="diff"' "a tab on a conversation without a worktree"
watch '?conversation=2'
say "Change the list."
wait_for 'Started.' "$j"
post /api/view '{"conversation": "3", "panel": "diff"}'
wait_for 'data-active-step' "$work/events"
wait_for 'data-narration' "$work/events"
wait_for 'Rewriting the list' "$work/events"
grep -q 'hunter2' "$work/events" && grep 'data-narration' "$work/events" | grep -q 'hunter2' && fail "a password in the live line"
expect "$(grep 'data-narration' "$work/events" | tail -1)" '\[redacted\]' "the scrubbed word"
touch "$(sed -n 's/.* workspace 3 "\([^"]*\)".*/\1/p' "$j" | head -1)/go"
wait_for 'Changed it.' "$j"
idle

# ---- working
page=$(get '/?conversation=3&panel=diff')
expect "$page" 'data-diff-pill' "the pill"
expect "$page" 'data-diff="working"' "the working diff"
expect "$page" 'data-diff-group="Tests"' "tests in their own group"
expect "$page" 'data-diff-group="Markdown"' "Markdown in its own"
expect "$page" 'data-diff-file="notes.md"' "an untracked file"
expect "$page" 'data-row-file' "the files under the branch's sidebar row"
expect "$page" 'data-steps="2"' "the branch's calls folded"
refuse "$page" 'df-line df-add' "lines before a file is opened"
post /api/diff-fold '{"conversation": 3, "path": "list.txt"}'
post /api/diff-fold '{"conversation": 3, "path": "dot.png"}'
page=$(get '/?conversation=3&panel=diff')
expect "$page" 'df-line df-del.*<code>two</code>' "a removed line"
expect "$page" '<figcaption>before</figcaption>.*<figcaption>after</figcaption>' "the image before and after"
post /api/diff-comment '{"conversation": 3, "path": "list.txt", "side": "new", "line": 2, "quote": "2", "text": "Spell it out."}'
stop_server
start "$here/diff/script.agel"
expect "$(get '/?conversation=3&panel=diff')" 'data-diff-draft' "the draft after a restart"
watch '?conversation=3&panel=diff'
post /api/diff-review '{"open": "1"}'
wait_for 'data-diff-review' "$work/events"
post /api/diff-send '{"conversation": 3, "c0": "Spell it out, please.", "note": "Nearly there."}'
wait_for 'Review of `#3 against main` (1 comment)' "$j"
wait_for 'list.txt:2` (new)' "$j"
wait_for 'Landed it.' "$j"
wait_for ' landing "[^"]*-0" landed' "$j"
idle
page=$(get '/?conversation=3&panel=diff')
expect "$page" 'data-review-card' "the review as a folded card"
refuse "$page" 'data-diff-draft' "a sent draft"
expect "$page" 'data-diff="landed"' "the landed range"
expect "$page" 'data-diff-file="list.txt"' "its files"

# ---- the switch
post /api/compact-transcript '{}'
refuse "$(get '/?conversation=3')" 'data-steps=' "folds with the compact transcript off"
echo "diff: ok"
