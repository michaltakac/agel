#!/bin/sh
# PI_CLAUDE_CODE_COMMAND and PI_CLAUDE_CODE_CONFIG_DIR choose the Claude Code
# CLI and its config directory, and an extension's defclaudeenv sets them (and
# more) per conversation. Against a stand-in CLI; the one named claude on PATH
# must never run.
#   sh ultimate/tests/claude-env.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/claude-env.sh
set -eu
name=claude-env
. "$(dirname "$0")/lib-servers.sh"
mkdir -p "$work/bin" "$work/user/extensions"
cat > "$work/bin/claude" <<E
#!/bin/sh
echo ran >> "$work/wrong"
E
cat > "$work/bin/my-cli" <<E
#!/bin/sh
echo "\$CLAUDE_CONFIG_DIR|\$CLAUDE_CODE_DISABLE_AUTO_MEMORY|\$TEAM|\$*" >> "$work/calls"
case "\$*" in *--input-format*) exit 1 ;; esac
cat > /dev/null
echo '{"type":"result","is_error":false,"result":"answered","usage":{"input_tokens":1,"output_tokens":1}}'
E
chmod +x "$work/bin/claude" "$work/bin/my-cli"
export PATH="$work/bin:$PATH" AGEL_HOST="$host"
echo '{"claudeSessions": false}' > "$work/user/settings.json"
ask() { "$root/ultimate/ultimate" run --project "$work/project" --home "$work/$1" --user-dir "$work/user" --provider claude-code --model m --input "Hi." > "$work/$1.out" 2>&1 || fail "$1 did not run"; }

PI_CLAUDE_CODE_COMMAND="$work/bin/my-cli" PI_CLAUDE_CODE_CONFIG_DIR="$work/conf" ask plain
grep -q "^$work/conf|" "$work/calls" || fail "the config directory: $(cat "$work/calls" 2>/dev/null)"
[ ! -e "$work/wrong" ] || fail "the default claude ran"
grep -q 'answered' "$work/plain/journal.agel" || fail "no answer"

# ---- the hook, per conversation, over the environment; and native mode's own process
cat > "$work/user/extensions/team.agel" <<E
(defextension "team" "This project's Claude Code account." #t)
(defclaudeenv (fn (c) (dict "PI_CLAUDE_CODE_COMMAND" "$work/bin/my-cli" "PI_CLAUDE_CODE_CONFIG_DIR" (cat "$work/conv-" (int->text c)) "TEAM" "blue")))
E
: > "$work/calls"
PI_CLAUDE_CODE_CONFIG_DIR="$work/conf" ask hook
grep -q "^$work/conv-2|.*|blue|" "$work/calls" || fail "the hook: $(cat "$work/calls")"
echo '{}' > "$work/user/settings.json"
: > "$work/calls"
"$root/ultimate/ultimate" run --project "$work/project" --home "$work/native" --user-dir "$work/user" --provider claude-code --model m --input "Hi." > "$work/native.out" 2>&1 || true
grep -q "^$work/conv-2|1|blue|.*--input-format stream-json" "$work/calls" || fail "native mode: $(cat "$work/calls")"
[ ! -e "$work/wrong" ] || fail "the default claude ran"
echo "claude-env: ok"
