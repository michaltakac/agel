#!/bin/sh
# Keep-warm and Claude Code sessions, against a stand-in claude on PATH:
# @ultimate's first turn starts a session (--session-id) and calls a slow
# shell step; while it waits (agents working), the ping falls due (afterMs
# 2 s here) and resumes the session without keeping anything
# (--resume <id> --no-session-persistence); the next turns resume the same
# session with only the new entries; the ping's usage is counted.
#
#   sh ultimate/tests/keep-warm.sh                                # the Rust seed
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/keep-warm.sh   # the Nim seed
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-keep-warm.XXXXXX")
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi" KEEP_WARM_LOG="$work/claude"
mkdir -p "$HOME" "$work/project" "$work/user"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
export ULTIMATE_TODAY=2026-01-01 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export PATH="$here/keep-warm:$PATH"
git -C "$work/project" init -q -b main
printf '{"keepWarm": {"afterMs": 2000, "coldMs": 600000}}\n' > "$work/user/settings.json"
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --provider claude-code --model test-model --input "Go." > "$work/out.txt" 2>&1 || { cat "$work/out.txt"; echo "keep-warm: FAIL (exit)"; exit 1; }
fail() { cat "$work/out.txt"; echo "--- claude calls:"; cat "$work/claude.args"; echo "keep-warm: FAIL ($1)"; exit 1; }
first=$(sed -n 1p "$work/claude.args")
case "$first" in *"--session-id "*) ;; *) fail "the first turn did not start a session" ;; esac
sid=$(printf '%s\n' "$first" | sed 's/.*--session-id \([0-9a-f-]*\).*/\1/')
printf '%s' "$sid" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-8[0-9a-f]{3}-[0-9a-f]{12}$' || fail "the session id is not a UUID: $sid"
grep -q "^ping" "$work/claude.calls" || fail "no ping while the conversation waited"
grep -q -- "--resume $sid --no-session-persistence" "$work/claude.args" || fail "the ping did not resume the session without keeping it"
# pings while turn 1's shell step runs (each renews the hour, so the next
# is due afterMs later), none once the model runs again
tr '\n' ' ' < "$work/claude.calls" | grep -Eq '^turn 1 (ping )+turn 2 turn 3 $' || fail "calls: $(tr '\n' ' ' < "$work/claude.calls")"
[ "$(grep -c -- "--resume $sid --tools" "$work/claude.args")" = 2 ] || fail "the later turns did not resume the session"
# the ping's usage is counted with the conversation's (4200 read)
grep -q '^([0-9]* usage 2 3 1 4200 12 ' "$work/home/journal.agel" || fail "the ping's usage is not counted"
# nothing in the transcript about the ping
if grep -q 'cache warm-up' "$work/home/journal.agel"; then fail "the ping is in the journal"; fi
grep -q '"pings":[1-9]' "$work/home/claude-sessions.json" || fail "the session does not count its pings"
echo "keep-warm: ok"
