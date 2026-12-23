#!/bin/sh
# The Extensions panel's project decision, scopes and rows, and the Settings
# page: a project's own setup stays out until chosen, loads live, is kept per
# main checkout; switches save in the user's or the project's settings.json
# without touching other keys; a row opens to what the extension registers;
# settings files saved by hand are picked up; #open- links in Markdown.
#   sh ultimate/tests/manager.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/manager.sh
set -eu
name=manager
. "$(dirname "$0")/lib-servers.sh"
mkdir -p "$work/project/.ultimate/extensions" "$work/project/.ultimate/agents"
cat > "$work/project/.ultimate/extensions/hello.agel" <<'E'
(defextension "hello" "Says hello in the status line." #t)
(defstatus (fn () "<span data-hello>hello from the project</span>"))
(deftool "hello" #t "- (hello): greets.
second line" (fn (ctx args) (ok "hi")))
E
echo '{"extensions": {"enable": ["sounds"], "disable": ["diagrams"]}, "lander": {"checks": []}}' > "$work/project/.ultimate/settings.json"
printf -- '---\nname: greeter\ndescription: Greets.\n---\n\nGreet.\n' > "$work/project/.ultimate/agents/greeter.md"
cat > "$work/user/settings.json" <<'E'
{
  "keep": [],
  "ratio": 0.5,
  "extensions": { "disable": ["reel"], "other": {"x": [1, 2]} }
}
E
cat > "$work/script.agel" <<'E'
(ultimate
  "See [the keys](#open-shortcuts.open) and [nowhere](#open-nope.open).\n```call\n(codemode \"(places)\")\n```"
  "done-one")
E

start_server one --script "$work/script.agel"
open_stream "$work/events"
panel() { page '?panel=extensions'; }
ext() { curl -s "$url/api/ext-details?name=$1"; }
layer() { ext "$1" | grep -o '"layer":"[a-z]*"' | cut -d'"' -f4; }
on() { ext "$1" | grep -q '"enabled":true'; }

# ---- undecided: nothing of the project's is loaded, and setup says so
expect "$(panel)" 'data-project-setup="undecided"' "the decision"
refuse "$(page)" 'data-hello' "the project's extension ran undecided"
on reel && fail "extensions.disable in user settings"
[ "$(layer reel)" = user ] || fail "reel's layer: $(ext reel)"
expect "$(curl -s "$url/api/setup")" "undecided: this project's .ultimate/ is not loaded" "the setup area"

# ---- a switch saves for this user, and leaves the rest of the file as it was
post /api/ext-toggle '{"name": "video", "on": "no"}'
until_ok "video goes off" sh -c "curl -s '$url/api/ext-details?name=video' | grep -q '\"enabled\":false'"
f="$work/user/settings.json"
grep -q '"keep": \[\]' "$f" && grep -q '"ratio": 0.5' "$f" && grep -q '"other": {"x": \[1, 2\]}' "$f" || fail "other keys changed: $(cat "$f")"
python3 -c 'import json,sys; s=json.load(open(sys.argv[1]))["extensions"]; assert s["disable"] == ["reel", "video"], s' "$f" || fail "the list: $(cat "$f")"
post /api/ext-toggle '{"name": "reel", "on": "yes"}'
until_ok "reel goes on" on reel
python3 -c 'import json,sys; s=json.load(open(sys.argv[1]))["extensions"]; assert s["disable"] == ["video"] and s["enable"] == ["reel"], s' "$f" || fail "the lists: $(cat "$f")"
post /api/ext-toggle '{"name": "manager", "on": "no"}'
[ "$(layer manager)" = core ] && on manager || fail "the manager was turned off"
post /api/ext-toggle '{"name": "video", "on": "yes", "scope": "project"}'
[ "$code" = 409 ] || fail "a project switch before the decision answered $code"

# ---- choosing the project's setup loads it live
post /api/ext-decide '{"local": "yes"}'
until_ok "the project's extension runs" sh -c "curl -s '$url/' | grep -q data-hello"
expect "$(panel)" 'data-project-setup="local"' "the decision after it"
expect "$(panel)" 'data-ext="hello" data-source="project"' "its row"
[ "$(layer sounds)" = project ] || fail "sounds: $(ext sounds)"
on diagrams && fail "the project's disable list"
grep -q "\"$work/project\":true" "$work/user/trust.json" || fail "trust.json: $(cat "$work/user/trust.json")"
expect "$(page '?panel=agents')" 'greeter' "its agent"
post /api/panel '{"tab": "extensions"}'
post /api/ext-open '{"name": "hello"}'
wait_for 'data-ext-details="hello"' "$work/events"
wait_for '<b>hello</b> <span class="muted">(hello): greets.</span>' "$work/events"
d=$(ext mcp)
expect "$d" '"tools":["mcp"]' "mcp's tools"
expect "$d" '"documents":["/api/mcp-status"]' "its documents"
expect "$d" 'extensions/mcp.agel' "its file"

# ---- the project scope, and Use this project's setup everywhere
post /api/ext-toggle '{"name": "video", "on": "no", "scope": "project"}'
until_ok "the project's file" grep -q '"video"' "$work/project/.ultimate/settings.json"
until_ok "video is off here" sh -c "curl -s '$url/api/ext-details?name=video' | grep -q '\"layer\":\"project\"'"
post /api/ext-adopt '{}'
wait_for 'Copied 3 choices into' "$work/events"
python3 -c 'import json,sys; s=json.load(open(sys.argv[1]))["extensions"]; assert "sounds" in s["enable"] and "diagrams" in s["disable"], s' "$f" || fail "adopt: $(cat "$f")"

# ---- a settings file saved by hand is read again; one that does not parse is not
echo '{"extensions": {"disable": ["tasks"]}}' > "$f"
until_ok "a file saved by hand" sh -c "curl -s '$url/api/ext-details?name=tasks' | grep -q '\"enabled\":false'"
echo '{"extensions": {' > "$f"
sleep 3
on tasks && fail "a broken file dropped the settings"
echo '{}' > "$f"
until_ok "the file is whole again" on tasks

# ---- the Settings page: sections that fold, opened by id, kept
post /api/settings-open '{"id": "extensions"}'
wait_for 'data-settings-section="extensions" data-open' "$work/events"
wait_for 'settings-open' "$work/events"
s=$(page '?surface=settings')
expect "$s" 'data-surface="settings"' "the tab"
expect "$s" 'data-ext="mcp"' "the section's body"
for i in models agents secrets mcp automations shortcuts update setup; do expect "$s" "data-settings-section=\"$i\"" "the $i section"; done
for i in models agents secrets mcp automations shortcuts update setup tailscale; do post /api/settings-toggle "{\"id\": \"$i\"}"; done
s=$(page '?surface=settings')
expect "$s" 'Keyboard shortcuts' "shortcuts in Settings"
expect "$s" 'data-setup-area="Lander checks"' "setup in Settings"
post /api/settings-toggle '{"id": "extensions"}'
refuse "$(page '?surface=settings')" 'data-ext="mcp"' "a closed section still has its body"

# ---- #open- links
post /api/submit '{"text": "one", "mode": "steer"}'
wait_for 'done-one' "$j"
p=$(page '?conversation=2')
expect "$p" 'data-open-place="shortcuts.open" data-run="post:/api/settings-open?id=shortcuts"' "a place's link"
expect "$p" 'Keyboard shortcuts ↗' "the place's own title"
expect "$p" 'data-unavailable' "an unknown place is muted"
grep -q 'shortcuts.open' "$j" && grep -q 'codemode.*manager.open' "$j" || fail "places in codemode"

# ---- keep global: the project's pieces go quiet; the choice survives a restart and holds in a worktree
post /api/ext-decide '{"local": "no"}'
until_ok "the project's extension is quiet" sh -c "! curl -s '$url/' | grep -q data-hello"
post /api/ext-decide '{"local": "yes"}'
until_ok "and back" sh -c "curl -s '$url/' | grep -q data-hello"
kill "$server_pid"; wait "$server_pid" 2>/dev/null || true
(cd "$work/project" && git add -A && git commit -qm setup && git worktree add -q "$work/tree" -b side)
project="$work/tree"
start_server two --script "$work/script.agel"
expect "$(page)" 'data-hello' "a linked worktree shares the decision"
grep 'extension hook\|extension render\|^job' "$work"/*.out && fail "an extension failed"
echo "manager: ok"
