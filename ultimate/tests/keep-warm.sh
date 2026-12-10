#!/bin/sh
# Keep-warm and Claude Code sessions, against a stand-in claude on PATH:
# @ultimate's first turn starts a session (--session-id) and calls a slow
# shell step; while it waits (agents working), the ping falls due (afterMs
# 2 s here) and resumes the session without keeping anything
# (--resume <id> --no-session-persistence); the next turns resume the same
# session with only the new entries; the ping's usage is counted.
# Twice: native tools (the default; one warm Claude Code process for the
# turns, Ultimate's tools as its "sdk" MCP server, results answered to its
# tools/call requests), then call blocks ("claudeNativeTools": false).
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
export PATH="$here/keep-warm:$PATH" AGEL_HOST="$host"
git -C "$work/project" init -q -b main
for mode in native text; do
rm -rf "$work/home" "$work"/claude.* "$HOME/.claude"
if [ $mode = native ]; then extra=''; else extra=', "claudeNativeTools": false'; fi
printf '{"keepWarm": {"afterMs": 2000, "coldMs": 600000}%s}\n' "$extra" > "$work/user/settings.json"
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --provider claude-code --model test-model --input "Go." > "$work/out.txt" 2>&1 || { cat "$work/out.txt"; echo "keep-warm ($mode): FAIL (exit)"; exit 1; }
fail() { cat "$work/out.txt"; echo "--- claude calls:"; cat "$work/claude.args"; echo "keep-warm ($mode): FAIL ($1)"; exit 1; }
first=$(sed -n 1p "$work/claude.args")
case "$first" in *"--session-id "*) ;; *) fail "the first turn did not start a session" ;; esac
sid=$(printf '%s\n' "$first" | sed 's/.*--session-id \([0-9a-f-]*\).*/\1/')
printf '%s' "$sid" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-8[0-9a-f]{3}-[0-9a-f]{12}$' || fail "the session id is not a UUID: $sid"
grep -q "^ping" "$work/claude.calls" || fail "no ping while the conversation waited"
grep -- "--resume $sid " "$work/claude.args" | grep -q -- "--no-session-persistence" || fail "the ping did not resume the session without keeping it"
# pings while turn 1's shell step runs (each renews the hour, so the next
# is due afterMs later), none once the model runs again
tr '\n' ' ' < "$work/claude.calls" | grep -Eq '^turn 1 (ping )+turn 2 turn 3 $' || fail "calls: $(tr '\n' ' ' < "$work/claude.calls")"
[ $mode = native ] || [ "$(grep -c -- "--resume $sid --tools" "$work/claude.args")" = 2 ] || fail "the later turns did not resume the session"
# the ping's usage is counted with the conversation's (4200 read)
grep -q '^([0-9]* usage 2 3 1 4200 12 ' "$work/home/journal.agel" || fail "the ping's usage is not counted"
# nothing in the transcript about the ping
if grep -q 'cache warm-up' "$work/home/journal.agel"; then fail "the ping is in the journal"; fi
grep -q '"pings":[1-9]' "$work/home/claude-sessions.json" || fail "the session does not count its pings"
if [ $mode = native ]; then
  # one warm process for all three turns, answering Claude Code's MCP messages
  [ "$(grep -c -- "--session-id $sid" "$work/claude.args")" = 1 ] || fail "not one process for the turns"
  grep -q '"type":"sdk"' "$work/claude.args" || fail "no sdk MCP server"
  grep -q '"subtype":"initialize"' "$work/claude.control" || fail "no initialize request"
  grep '"request_id":"list"' "$work/claude.mcp" | head -1 | grep -q '"name":"bash".*"required":\["command"\]' || fail "tools/list"
  grep '"request_id":"call-a1"' "$work/claude.mcp" | grep -q 'slept' || fail "the slow call's result"
  grep '"request_id":"call-b2"' "$work/claude.mcp" | grep -q 'again' || fail "the second turn's first result"
  grep '"request_id":"call-b3"' "$work/claude.mcp" | grep -q 'third' || fail "a later call is not answered from the journal"
  [ "$(grep -c '"request_id":"list"' "$work/claude.mcp")" -ge 2 ] || fail "the ping did not list the same tools"
  grep -q '"type":"user"' "$work/claude.stdin.1" || fail "the first turn is not a stream-json message"
  grep -q '^([0-9]* entry [0-9]* assistant "Waiting on a slow step.' "$work/home/journal.agel" || fail "the reply's text is not in the journal"
  grep -q '"toolu_b3" (bash "echo third")' "$work/home/journal.agel" || fail "the second turn's calls"
  grep -q 'entry [0-9]* assistant "Done\."' "$work/home/journal.agel" || fail "the last reply (split across messages) is lost"
fi
echo "keep-warm ($mode): ok"
done
