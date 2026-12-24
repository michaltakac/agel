#!/bin/sh
# The lander's details, as the original's workspaces: checkouts made and
# removed by the project's own path/add/remove; the remote's new commits
# merged before landing, and integrated once more when a push is rejected;
# stale references the landing touched; the landed branch's checkout freed;
# a check that falls silent stopped with its failed test lines, and not
# run again; a pass the tester recorded for the same tree reused; the
# landing lock another program holds; no isolation without a first commit.
#   sh ultimate/tests/lander.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/lander.sh
set -eu
name=lander
. "$(dirname "$0")/lib.sh"
p="$work/project"
fresh() { rm -rf "$work/home"; git -C "$p" worktree prune; git -C "$p" branch -q -D ultimate/3 2>/dev/null || true; }

# ---- templates, the remote ahead, a rejected push, stale references
git init -q --bare -b main "$work/origin.git"
mkdir -p "$p/docs"
echo notes > "$p/docs/kept.md"
printf 'Read `docs/kept.md` and [the guide](docs/gone.md), later `docs/planned.md`.\n' > "$p/AGENTS.md"
mkdir -p "$p/.ultimate"; printf '# written later\ndocs/planned.md\n' > "$p/.ultimate/refs-ignore"
git -C "$p" add -A && git -C "$p" commit -qm docs
git -C "$p" remote add origin "$work/origin.git" && git -C "$p" push -q origin main
git clone -q "$work/origin.git" "$work/other"
( cd "$work/other" && echo r > remote.txt && git add -A && git commit -qm "Remote one" && git push -q origin main )
cat > "$work/check.sh" <<EOF
echo ran >> "$work/checks"
if [ ! -f "$work/moved" ]; then
  touch "$work/moved"; cd "$work/other" && echo s > second.txt && git add -A && git commit -qm "Remote two" && git push -q origin main
fi
echo check ok
EOF
cat > "$work/user/settings.json" <<EOF
{"lander": {"checks": ["sh $work/check.sh"], "push": "origin"},
 "isolates": {"worktree": {"path": "$work/trees/{name}",
   "add": "git worktree add -q --detach {path} && echo {name} >> $work/added",
   "remove": "git worktree remove {path} && echo {name} >> $work/removed"}}}
EOF
run "$here/lander/script.agel" --input "Land a."
out=$(cat "$work/out.txt")
has "$(cat "$work/added")" '^ult-[0-9a-f]*-3$' "the add template"
has "$(cat "$work/added")" '^ult-lander-[0-9a-f]*$' "the lander's checkout too"
has "$out" "$work/trees/ult-.*-3" "the branch ran in the templated path"
has "$out" 'Landed .* on main · pushed to origin' "landed and pushed"
[ "$(git -C "$work/origin.git" rev-parse main)" = "$(git -C "$p" rev-parse main)" ] || fail "the remote and the project differ"
for f in remote.txt second.txt a.txt; do [ -f "$p/$f" ] || fail "$f is not on main"; done
[ "$(wc -l < "$work/checks" | tr -d ' ')" = 2 ] || fail "the check should run once per attempt"
has "$out" 'AGENTS.md:1: `docs/gone.md` does not exist' "the stale link"
hasnt "$out" '`docs/kept.md` does not exist' "a path that exists"
hasnt "$out" '`docs/planned.md` does not exist' "a path in refs-ignore"
has "$(cat "$work/removed")" '^ult-[0-9a-f]*-3$' "the landed branch's checkout is freed by the remove template"

# ---- a silent check, and the tester's pass reused
fresh
printf 'echo t >> "%s/tests-ran"\necho fine\n' "$work" > "$p/run-test.sh"
git -C "$p" add -A && git -C "$p" commit -qm test-script
printf '{"lander": {"checks": ["sh run-test.sh"]}}' > "$work/user/settings.json"
run "$here/lander/script.agel" --input "Land a."
out=$(cat "$work/out.txt")
has "$out" 'checked: sh run-test.sh · cached (' "the tester's pass counts"
[ "$(wc -l < "$work/tests-ran" | tr -d ' ')" = 1 ] || fail "the lander ran the test again"

fresh
printf '{"lander": {"checks": ["echo tried >> %s/tried; echo not ok 1 - thing; sleep 100"]}}' "$work" > "$work/user/settings.json"
export ULTIMATE_LANDER_SILENCE_MS=4000
run "$here/lander/script.agel" --input "Land a."
unset ULTIMATE_LANDER_SILENCE_MS
out=$(cat "$work/out.txt")
has "$out" 'stopped: no output for 4 s' "the silence limit"
has "$out" 'Failed so far:' "the failed test lines"
[ "$(wc -l < "$work/tried" | tr -d ' ')" = 1 ] || fail "a failed check ran again"

# ---- the landing lock
fresh
printf '{}' > "$work/user/settings.json"
before=$(git -C "$p" rev-parse main)
{ echo "BEGIN EXCLUSIVE; SELECT 'mine';"; sleep 600; } | sqlite3 "$p/.git/ultimate-landing.lock.db" > "$work/lock" &
holder=$!
wait_for mine "$work/lock"
export ULTIMATE_LANDING_LOCK_MS=1000
run "$here/lander/script.agel" --input "Land a."
unset ULTIMATE_LANDING_LOCK_MS
pkill -P $$ -f 'sleep 600' 2>/dev/null || true; kill $holder 2>/dev/null || true
has "$(cat "$work/out.txt")" 'Another lander (unknown) has held .*ultimate-landing.lock.db for 1 s' "the held lock"
[ "$(git -C "$p" rev-parse main)" = "$before" ] || fail "it landed without the lock"

# ---- no commit, no isolation
fresh; rm -rf "$p"; mkdir -p "$p"; git -C "$p" init -q -b main; echo x > "$p/x.txt"
run "$here/lander/script.agel" --input "Land a."
has "$(cat "$work/out.txt")" 'The project has no commit yet, so a branch cannot have its own checkout. Make the first commit' "isolation refused"
grep -q ' conv 3 ' "$j" && fail "a refused branch made a conversation"
echo "lander: ok"
