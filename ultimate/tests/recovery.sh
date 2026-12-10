#!/bin/sh
# Crash recovery: the core is killed (kill -9) in the middle of a tool call.
# The next process answers the unsafe call "interrupted", reruns the
# replay-safe one (read), and finishes the turn. Then a torn record is left
# at the end of the journal; the next process cuts it off and goes on.
#
#   sh ultimate/tests/recovery.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/recovery.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-recovery.XXXXXX")
# Never the real logins: Claude Code's, the Codex CLI's and Pi's stay out.
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
trap 'rm -rf "$work"' EXIT
export ULTIMATE_TODAY=2026-01-01 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$work/project"
git -C "$work/project" init -q -b main
echo "zebra-42" > "$work/project/notes.txt"
run() {
  AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" \
    --user-dir "$work/user" --script "$here/recovery/script.agel" "$@"
}
fail() { cat "$work/out.txt"; echo "recovery: FAIL ($1)"; exit 1; }
journal="$work/home/journal.agel"
if run --input "Read the notes." > "$work/out.txt" 2>&1; then fail "the core was not killed"; fi
grep -q "notes.txt" "$journal" || fail "no call in the journal"
grep -q "zebra-42" "$journal" && fail "the read ran before the crash"
run >> "$work/out.txt" 2>&1 || fail "restart failed"
grep -q "interrupted" "$journal" || fail "bash not answered interrupted"
grep -q "zebra-42" "$journal" || fail "read did not rerun"
grep -q "Recovered" "$journal" || fail "turn did not finish"
records=$(wc -l < "$journal")
printf '(999 entry 2 user "torn' >> "$journal"
run --input "Still there?" >> "$work/out.txt" 2>&1 || fail "torn tail broke the boot"
grep -q "^(999 " "$journal" && fail "torn record kept"
grep -q "Still here after the torn record" "$journal" || fail "no reply after the torn tail"
[ "$(wc -l < "$journal")" -gt "$records" ] || fail "journal did not grow"
[ -n "${SHOW:-}" ] && cat "$work/out.txt"
echo "recovery: ok"
