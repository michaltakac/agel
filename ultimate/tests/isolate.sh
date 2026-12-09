#!/bin/sh
# Subagent isolates (the original's isolate: worktree): a child whose
# definition asks for one works in its own checkout from its parent's HEAD;
# land fast-forwards the parent's checkout to its clean tip; discard removes
# a clean checkout and keeps the branch, and refuses a dirty one, whose
# paths stop lists. A child without isolate works in its parent's checkout,
# and a project without git refuses an isolated start.
#
#   sh ultimate/tests/isolate.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/isolate.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-isolate.XXXXXX")
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
export GIT_AUTHOR_NAME=Agel GIT_AUTHOR_EMAIL=agel@example.invalid
export GIT_COMMITTER_NAME=Agel GIT_COMMITTER_EMAIL=agel@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$HOME" "$work/project" "$work/user/agents" "$work/plain"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
fail() { echo "isolate: FAIL: $*"; echo "--- output"; cat "$work/out.txt"; exit 1; }
printf -- '---\nname: iso\ndescription: Works in its own checkout.\nisolate: worktree\ntools: [read, bash]\n---\nDo the task.\n' > "$work/user/agents/iso.md"
printf -- '---\nname: plain\ndescription: Works in the parent checkout.\ntools: [read, bash]\n---\nDo the task.\n' > "$work/user/agents/plain.md"
( cd "$work/project" && git init -q -b main && echo hi > hello.txt && git add -A && git commit -qm init )
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --script "$here/isolate/script.agel" --input "Add a.txt in an isolate." > "$work/out.txt" 2>&1 || fail "run failed"
journal=$(cat "$work/home/journal.agel")
expect() { printf '%s' "$journal" | grep -q -- "$1" || fail "$2: no '$1' in the journal"; }
expect "You work in your own checkout, .*worktrees/3" "isolate brief"
expect "worktrees/3" "the child ran in its checkout"
expect "Landed #3: your checkout fast-forwarded to" "land"
expect "Removed #3's checkout; its branch ultimate/3 stays" "discard"
expect "#5's checkout has uncommitted changes; discard removes only a clean one" "discard refuses a dirty checkout"
expect "#5's checkout has uncommitted changes; message it to commit them" "land refuses a dirty checkout"
expect "Uncommitted in its checkout: ?? c.txt" "stop lists the uncommitted paths"
[ "$(git -C "$work/project" log -1 --format=%s)" = "Add a" ] || fail "the project did not fast-forward"
[ -f "$work/project/b.txt" ] || fail "a child without isolate did not work in the parent's checkout"
[ ! -d "$work/home/worktrees/3" ] || fail "discard left the checkout"
git -C "$work/project" rev-parse -q --verify ultimate/3 >/dev/null || fail "discard deleted the branch"
# Without git an isolated start is refused and makes no child.
printf '(ultimate\n  "```call\\n(subagent \\"iso\\" \\"x\\")\\n```"\n  "No git.")\n' > "$work/plain.agel"
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/plain" --home "$work/home2" --user-dir "$work/user" \
  --script "$work/plain.agel" --input "Try." > "$work/out.txt" 2>&1 || fail "plain run failed"
grep -q "an isolated subagent needs a git repository" "$work/home2/journal.agel" || fail "no refusal without git"
grep -q "conv 3 subagent" "$work/home2/journal.agel" && fail "a refused start made a child"
echo "isolate: ok"
