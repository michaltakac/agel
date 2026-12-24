#!/bin/sh
# The setup areas, their popover with fix buttons, and the hidden note to
# @ultimate: once when the warnings change, once when they clear.
#   sh ultimate/tests/setup.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/setup.sh
set -eu
name=setup
. "$(dirname "$0")/lib-servers.sh"
mkdir -p "$work/user/agents" "$work/user/extensions"
echo '{}' > "$work/project/package.json"
printf -- '---\nname: pinned\ndescription: x\nmodel: anthropic/claude-opus-5-5\n---\n\nWork.\n' > "$work/user/agents/pinned.md"
printf -- '---\nname: scout\ndescription: mine\n---\n\nLook around.\n' > "$work/user/agents/scout.md"
printf 'no frontmatter\n' > "$work/user/agents/bad.md"
echo '(defextension "wonky" "Fails." #t) (no-such-function)' > "$work/user/extensions/wonky.agel"
now=$(date +%s)000
printf '{"providers": {"openai": {"lastFail": %s, "lastAuth": %s, "error": "401 invalid key"}}}' "$now" "$now" > "$work/user/health.json"
settings() { printf '{"cloud": {"url": "https://cloud.invalid"}, "mcpServers": {"m": {"command": "true", "args": ["${M_KEY}"]}}%s}' "$1" > "$work/user/settings.json"; }
settings ''
echo '(ultimate "@saw:Setup issues on this machine" "second" "@saw:Setup issues resolved" "fourth")' > "$work/script.agel"
unset ANTHROPIC_API_KEY ULTIMATE_CLOUD_TOKEN ULTIMATE_CLOUD_SNAPSHOT_KEY 2>/dev/null || true

start_server one --script "$work/script.agel"
open_stream "$work/events"
until_ok "the server's first tick" test -s "$j"
s=$(curl -s "$url/api/setup")
expect "$s" '"area":"Agent models","status":"warn","summary":"pinned → anthropic: no login here"' "a pinned model without a login"
expect "$s" 'agents/bad.md' "a definition that does not parse"
expect "$s" 'agents/scout.md replaces the built-in scout' "a replaced built-in"
expect "$s" 'openai ✗ 401 invalid key' "a failing provider"
expect "$s" '"area":"Secrets","status":"warn","summary":"M_KEY missing","impact":"Without it, mcp can' "a secret the user's settings need"
expect "$s" 'optional: ' "an optional secret is only a note"
expect "$s" 'wonky.agel failed to load' "a broken extension"
expect "$s" 'half set up: ULTIMATE_CLOUD_TOKEN, ULTIMATE_CLOUD_SNAPSHOT_KEY missing' "a half joined cloud"
expect "$s" '"area":"Worktree setup","status":"warn","summary":"none, though the project has package.json"' "no worktree setup"
expect "$s" '"area":"Lander checks","status":"info"' "no lander checks"
n=$(printf '%s' "$s" | grep -o '"status":"warn"' | wc -l | tr -d ' ')
expect "$(page)" "data-setup-issues=\"$n\"" "the status item counts the warnings"
printf '%s' "$s" | python3 -c 'import json,sys; o=["warn","info","ok"]; st=[o.index(i["status"]) for i in json.load(sys.stdin)["issues"]]; assert st == sorted(st), st' || fail "warnings do not come first"
post /api/dialog '{"name": "setup"}'
wait_for 'data-setup-area="Secrets" data-status="warn"' "$work/events"
wait_for 'data-run="post:/api/secret-edit?name=M_KEY">Add<' "$work/events"
wait_for 'data-run="post:/api/dialog?name=cloud-join">Join<' "$work/events"
wait_for 'Log in again<' "$work/events"

# ---- @ultimate hears of them once
post /api/submit '{"text": "one", "mode": "steer"}'
wait_for 'saw Setup issues on this machine: yes' "$j"
post /api/submit '{"text": "two", "mode": "steer"}'
wait_for 'assistant "second"' "$j"
[ "$(grep -c 'setup-note "' "$j")" = 1 ] || fail "the note was repeated unchanged"
refuse "$(page)" 'Without it, mcp' "the note shows in the transcript"

# ---- fixed: the item goes and @ultimate hears it is resolved
rm "$work/user/agents/pinned.md" "$work/user/agents/scout.md" "$work/user/agents/bad.md" "$work/user/health.json"
kill "$server_pid"; wait "$server_pid" 2>/dev/null || true
rm "$work/user/extensions/wonky.agel"
echo '{"isolates": {"worktree": {"setup": ["true"]}}}' > "$work/user/settings.json"
start_server one --script "$work/script.agel"
open_stream "$work/events2"
refuse "$(curl -s "$url/api/setup")" '"status":"warn"' "warnings left"
refuse "$(page)" 'data-setup-issues' "the item is still there"
post /api/submit '{"text": "three", "mode": "steer"}'
wait_for 'saw Setup issues resolved: yes' "$j"

# ---- "onboarding": false: no Get ready on its own; asked for, only the walkthrough
bare() { # settings: the first page of a fresh home without --provider
  echo "$1" > "$work/user/settings.json"
  rm -rf "$work/bare-home"; : > "$work/bare.out"
  AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "$work/project" --home "$work/bare-home" --user-dir "$work/user" --script "$work/script.agel" > "$work/bare.out" 2>&1 &
  server_pid=$!; pids="$pids $server_pid"
  wait_for '^Ultimate: http://127' "$work/bare.out"
  url=$(sed -n 's/^Ultimate: //p' "$work/bare.out" | head -1)
  p=$(page)
}
bare '{}'
expect "$p" 'data-form="/api/getready"' "Get ready on a first run"
kill "$server_pid"; wait "$server_pid" 2>/dev/null || true
bare '{"onboarding": false}'
refuse "$p" 'data-form="/api/getready"' "Get ready though onboarding is off"
curl -s -o /dev/null -H 'Content-Type: application/json' -d '{"walkthrough": "yes"}' "$url/api/onboard"
wait_for 'Walkthrough only' "$work/bare-home/journal.agel"
echo "setup: ok"
