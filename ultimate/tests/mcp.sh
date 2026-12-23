#!/bin/sh
# The mcp extension against a fake server (tests/mcp/server.py), over stdio
# and Streamable HTTP: listings with schemas, match, errors with hints,
# tools/list_changed, secrets in headers and env, disabled and project
# entries, retries, reconnects, and a stopped call.
#   sh ultimate/tests/mcp.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/mcp.sh
set -eu
name=mcp
. "$(dirname "$0")/lib.sh"
fake="$here/mcp/server.py"
py=$(command -v python3)
"$py" "$fake" http "$work/port" "$work/http.log" "$work/" > "$work/http.out" 2>&1 &
pids="$pids $!"
wait_for . "$work/port"
port=$(cat "$work/port")
mkdir -p "$work/elsewhere" "$work/project/.ultimate"
settings() { # many's extra fields
  cat > "$work/user/settings.json" <<E
{"mcpServers": {
  "files": {"command": "$py", "args": ["$fake", "stdio", "$work/"], "cwd": "$work/elsewhere", "env": {"EXTRA": "x-\${FILES_TOKEN}", "LOG": "$work/files.log"}},
  "many": {"command": "$py", "args": ["$fake", "stdio", "$work/"], "env": {"MANY": "600"}$1},
  "off": {"command": "$py", "args": [], "disabled": true},
  "late": {"command": "$py", "args": ["$fake", "stdio", "$work/"], "env": {"NEEDS": "$work/ready"}},
  "broken": {"args": []},
  "shared": {"command": "false"},
  "web": {"type": "http", "url": "http://127.0.0.1:$port/mcp", "headers": {"Authorization": "Bearer \${WEB_TOKEN}"}}
}}
E
}
settings ''
printf '{"mcpServers": {"shared": {"command": "%s", "args": ["%s", "stdio", "%s/"]}}}' "$py" "$fake" "$work" > "$work/project/.ultimate/settings.json"
printf '{"FILES_TOKEN": "files-s3cret"}' > "$work/user/secrets.json"

start_server one --trust --script "$here/mcp/script.agel"
open_stream "$work/events"
status() { curl -s "$url/api/mcp-status"; }
state() { status | "$py" -c 'import json,sys; s={x["name"]: x for x in json.load(sys.stdin)["servers"]}.get(sys.argv[1], {}); print(s.get(sys.argv[2], ""))' "$1" "$2"; }
is() { [ "$(state "$1" "$2")" = "$3" ]; }
until_ok "files connects" is files state connected
until_ok "many connects" is many state connected
is files tools 9 || fail "the second page of tools: $(status)"
is off state '' || fail "a disabled server is configured"
until_ok "the project's entry wins" is shared state connected
is shared source project || fail "shared comes from $(state shared source)"
is broken error 'Invalid entry: needs a command or a url' || fail "an invalid entry: $(status)"

# ---- a missing secret: named, with an Add button, declared, and connected once saved
is web missing WEB_TOKEN || fail "the missing secret: $(status)"
post /api/dialog '{"name": "mcp"}'
wait_for 'data-mcp-server="web" data-state="failed"' "$work/events"
wait_for '>Add WEB_TOKEN<' "$work/events"
wait_for 'retry in ' "$work/events"
expect "$(page)" 'data-mcp="failed"' "the chip"
expect "$(page '?panel=secrets')" 'Used by the MCP server web' "the Secrets panel"
[ -s "$work/http.log" ] && fail "the server was called without its secret"
post /api/secret-set '{"name": "WEB_TOKEN", "value": "s3cret-token"}'
until_ok "web connects once the secret is there" is web state connected
grep -q 'tools/list session=sess-1 proto=2025-06-18' "$work/http.log" || fail "session and protocol headers: $(cat "$work/http.log")"
wait_for 'listening sess-1' "$work/http.log"
ps -axo command | grep -v grep | grep -q 's3cret-token' && fail "a secret header shows in the process list"

# ---- the stderr line, and a retry that succeeds
until_ok "late fails" is late state failed
case "$(state late error)" in *'not ready: the file is missing'*) ;; *) fail "late's error: $(state late error)" ;; esac
touch "$work/ready"
until_ok "late connects on a retry" is late state connected
wait_for 'roots .*file://.*/project' "$work/files.log"

# ---- the tool
post /api/submit '{"text": "one", "mode": "steer"}'
wait_for 'one-done' "$j"
has() { grep -q -- "$1" "$j" || fail "the journal has no '$1'"; }
has 'files (stdio, connected): 9 tools'
has 'gws_docs_get: The gws_docs_get tool.'
has 'input: {.*properties.*required'
has 'files: 2 tools match /(?i)^GWS_docs/i'
has 'MCP files/gws_docs_list needs text; nothing was sent.*input: '
has 'match is not a valid regex'
has 'EXTRA=x-files-s3cret cwd=.*/elsewhere'
has 'half.*: 0.5'
grep 'EXTRA=' "$j" | grep -q 'list.*: \[\]' || fail "an empty list in the arguments did not arrive as one"
has 'refused politely.*refuse input: '
has 'MCP files/bad failed: Invalid params for bad.*bad input: '
has 'files lists no tool gws_docs_fetch. Its gws_ tools: gws_docs_get, gws_docs_list, gws_mail_send.'
has 'The arguments are not a JSON object: nope'
has 'No MCP server named off. Configured: '
has 'Their input schemas do not fit in one result'
has 'bulk_tool_0599'
grep -q 'files-s3cret' "$work/user/settings.json" && fail "the settings file was changed"

# ---- list_changed, and a dropped connection that comes back
post /api/submit '{"text": "two", "mode": "steer"}'
wait_for 'two-done' "$j"
has 'grown: The grown tool.'
has 'MCP files/die failed: Disconnected'
until_ok "files comes back" is files state connected

# ---- over HTTP: a call, a rate limit that keeps the connection, list_changed on the stream
post /api/submit '{"text": "three", "mode": "steer"}'
wait_for 'three-done' "$j"
has 'ran gws_mail_send'
has 'MCP web/slow failed: HTTP 429 (rate limited): slow down'
has 'MCP web/bad failed: Invalid params'
is web state connected || fail "a rate limit dropped the connection"
[ "$(grep -c '^initialize' "$work/http.log")" = 1 ] || fail "web connected again"
until_ok "web's tools follow list_changed" is web tools 10

# ---- a stopped call is cancelled at the server, which stays
post /api/submit '{"text": "four", "mode": "steer"}'
wait_for 'web: 1 tools match /grown/i' "$j"
sleep 0.5
starts=$(grep -c started "$work/files.log")
post /api/stop '{}'
wait_for 'aborted: the user stopped the run' "$j"
wait_for cancelled "$work/files.log"
is files state connected || fail "Stop closed the server"
post /api/submit '{"text": "five", "mode": "steer"}'
wait_for 'five-done' "$j"
has 'ran gws_docs_get'
[ "$(grep -c started "$work/files.log")" = "$starts" ] || fail "Stop restarted the server"

# ---- Reconnect, and a saved settings file reconnects every server
post /api/mcp-reconnect '{"name": "files"}'
[ "$code" = 200 ] || fail "reconnect answered $code"
until_ok "files reconnects" is files state connected
[ "$(grep -c started "$work/files.log")" -gt "$starts" ] || fail "Reconnect did not start it again"
post /api/mcp-reconnect '{"name": "nobody"}'
[ "$code" = 404 ] || fail "an unknown server answered $code"
settings ', "disabled": true'
until_ok "a disabled server leaves" is many state ''
until_ok "the others reconnect" is files state connected

# ---- off: the servers stop
post /api/ext-toggle '{"name": "mcp", "on": "no"}'
until_ok "the servers stop" sh -c "! pgrep -f '$fake stdio $work/' > /dev/null"
kill "$server_pid"
wait "$server_pid" 2>/dev/null || true
until_ok "the notification stream ends with the server" sh -c "! ps -axo command | grep -v grep | grep -q 'cfg=.*curl -s -N -K'"
grep 'extension hook\|extension render\|pump:\|^job' "$work/one.out" && fail "an extension failed"
echo "mcp: ok"
