#!/bin/sh
# Live redefinition, under the supervisor: @ultimate edits the to-do tool's
# empty text and calls (reload); the candidate passes the self-test, the
# changed function is evaluated in the running world (no swap, no new
# process) and the next (todo list) answers with the new text; the
# known-good copy takes the file and changes.agel records it. Then a changed
# state variable is refused with what needs (restart).
#
#   sh ultimate/tests/reload.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/reload.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-reload.XXXXXX")
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
export ULTIMATE_TODAY=2026-01-01 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$work/project" "$work/clone"
git -C "$work/project" init -q -b main
mkdir -p "$work/clone/extensions"
for f in $(cat "$root/ultimate/manifest") manifest codemode-lib.agel supervisor.agel ultimate-supervised; do
  cp "$root/ultimate/$f" "$work/clone/$f"
done
cp -R "$root/ultimate/agents" "$work/clone/agents"
AGEL_HOST="$host" ULTIMATE_CLONE="$work/clone" "$work/clone/ultimate-supervised" run \
  --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --script "$here/reload/script.agel" --input "Reload yourself." > "$work/out.txt" 2>&1 || { cat "$work/out.txt"; echo "reload: FAIL (exit)"; exit 1; }
fail() { cat "$work/out.txt"; echo "reload: FAIL ($1)"; exit 1; }
grep -q 'tool "[0-9.]*" "todo" "(no to-dos)"' "$work/home/journal.agel" || fail "the first to-do list"
grep -q 'Reloaded 1 definition(s) in the running world' "$work/home/journal.agel" || fail "no reload"
grep -q 'ext.agel: deftool \\"todo\\"' "$work/home/journal.agel" || fail "the reload does not name the todo tool"
grep -q 'tool "[0-9.]*" "todo" "(nothing to do)"' "$work/home/journal.agel" || fail "the running world does not answer with the new text"
if grep -q "swapped to core generation" "$work/out.txt"; then fail "a swap instead of a reload"; fi
grep -q '(nothing to do)' "$work/home/core-good/ext.agel" || fail "the known-good copy did not take the file"
grep -q 'core live reloaded' "$work/home/changes.agel" || fail "changes.agel"
grep -q 'these changes need (restart).*warm-checked' "$work/home/journal.agel" || fail "a changed state variable was not refused"
grep -q 'Reloaded once, refused once.' "$work/home/journal.agel" || fail "the conversation did not finish"
echo "reload: ok"
