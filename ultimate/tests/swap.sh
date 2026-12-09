#!/bin/sh
# Core swap with rollback, under the supervisor: @ultimate appends a line to
# its own prelude and calls (restart); the candidate passes the self-test and
# becomes the known-good core. Then it breaks the prelude and restarts; the
# candidate fails the self-test, the known-good copy is restored, and the
# conversation continues on it.
#
#   sh ultimate/tests/swap.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/swap.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-swap.XXXXXX")
# Never the real logins: Claude Code's, the Codex CLI's and Pi's stay out.
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
trap 'rm -rf "$work"' EXIT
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
  --script "$here/swap/script.agel" --input "Swap the core twice." > "$work/out.txt" 2>&1 || { cat "$work/out.txt"; echo "swap: FAIL (exit)"; exit 1; }
fail() { cat "$work/out.txt"; echo "swap: FAIL ($1)"; exit 1; }
grep -q "supervisor: swapped to core generation 2" "$work/out.txt" || fail "no swap"
grep -q "rolled back to the last good core" "$work/out.txt" || fail "no rollback"
[ "$(tail -1 "$work/clone/prelude.agel")" = "; generation 2" ] || fail "prelude not restored"
grep -q "Build changed" "$work/home/journal.agel" || fail "no Build changed entry"
grep -q "Build rolled back" "$work/home/journal.agel" || fail "no Build rolled back entry"
grep -q "Rolled back to generation 2" "$work/out.txt" || fail "conversation did not finish"
[ "$(ls "$work/home/backups" | wc -l | tr -d ' ')" = 1 ] || fail "expected one journal backup"
[ -n "${SHOW:-}" ] && cat "$work/out.txt"
echo "swap: ok"
