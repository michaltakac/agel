#!/bin/sh
# Tailscale, as the original's, against a fake tailscale CLI: a stable
# per-project HTTPS port in tailscale.json, admission of Serve requests only
# for the served host, the exact Origin, the fetch-metadata rule and an
# allowed login (the owner, or tailscale.allow in user settings), stop that
# turns off only its own port, and problem states with hints.
#   sh ultimate/tests/tailscale.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/tailscale.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-tailscale.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "tailscale: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$work/fake" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
cat > "$work/fake/tailscale" <<'SH'
#!/bin/sh
echo "$*" >> "$TS_FAKE/calls"
case "$1" in
  status) cat "$TS_FAKE/status.json" ;;
  serve) if [ "$2" = status ]; then cat "$TS_FAKE/serve.json" 2>/dev/null; exit 0; fi
         if [ -f "$TS_FAKE/serve-fail" ]; then cat "$TS_FAKE/serve-fail" >&2; exit 1; fi ;;
esac
SH
chmod +x "$work/fake/tailscale"
printf '{"BackendState":"Running","Self":{"UserID":7,"DNSName":"box.tail1.ts.net."},"User":{"7":{"LoginName":"owner@example.com"}}}' > "$work/fake/status.json"
printf '{"ports":{"/some/other/project":{"port":4747,"owner":"1:abc"}}}' > "$work/user/tailscale.json"
export TS_FAKE="$work/fake" TAILSCALE_COMMAND="$work/fake/tailscale"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4829)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/health-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
post() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "$2" "$url$1" || true; }
expect() { printf '%s' "$1" | grep -qF -- "$2" || fail "$3"; }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
remote() { # login, then more curl args
  login=$1; shift
  if [ -n "$login" ]; then code -H "Host: box.tail1.ts.net:4748" -H "X-Forwarded-For: 100.64.0.9" -H "Tailscale-User-Login: $login" "$@"
  else code -H "Host: box.tail1.ts.net:4748" -H "X-Forwarded-For: 100.64.0.9" "$@"; fi
}

# ---- before serving, a forwarded request is refused
[ "$(remote owner@example.com "$url/")" = 403 ] || fail "a forwarded request was admitted before serving"
# ---- serve: a stable port beside the other project's, the owner allowed
post /api/tailscale '{}'
n=0; until grep -q 'serve --bg --https=4748' "$work/fake/calls" 2>/dev/null; do n=$((n + 1)); [ $n -lt 200 ] || fail "no serve call: $(cat "$work/fake/calls")"; sleep 0.05; done
grep -q "\"$work/project\":{\"port\":4748,\"owner\":\"[0-9]*:[0-9a-f]*\"}" "$work/user/tailscale.json" || fail "registry: $(cat "$work/user/tailscale.json")"
grep -q '"/some/other/project":{"port":4747' "$work/user/tailscale.json" || fail "the other project's port was lost"
st=$(curl -s "$url/api/tailscale-status")
expect "$st" '"state":"ready"' "ready: $st"
expect "$st" '"url":"https://box.tail1.ts.net:4748"' "the URL"
expect "$st" '"allow":["owner@example.com"]' "the owner is allowed by default"
[ "$(remote owner@example.com "$url/")" = 200 ] || fail "the owner was refused"
[ "$(remote eve@example.com "$url/")" = 403 ] || fail "another login was admitted"
[ "$(remote "" "$url/")" = 403 ] || fail "a request without a login was admitted"
[ "$(code -H 'Host: box2.tail1.ts.net:4748' -H 'X-Forwarded-For: 1.2.3.4' -H 'Tailscale-User-Login: owner@example.com' "$url/")" = 403 ] || fail "another host was admitted"
[ "$(code -H 'X-Forwarded-For: 1.2.3.4' -H 'Tailscale-User-Login: owner@example.com' "$url/")" = 403 ] || fail "a forwarded loopback Host was treated as local"
[ "$(remote owner@example.com -H 'Origin: https://evil.example' "$url/api/tailscale-status")" = 403 ] || fail "a foreign Origin was admitted"
[ "$(remote owner@example.com -H 'Origin: https://box.tail1.ts.net:4748' "$url/api/tailscale-status")" = 200 ] || fail "the served Origin was refused"
[ "$(remote owner@example.com -H 'Sec-Fetch-Site: cross-site' "$url/api/tailscale-status")" = 403 ] || fail "a cross-site API request was admitted"
[ "$(remote owner@example.com -H 'Sec-Fetch-Site: cross-site' -H 'Sec-Fetch-Mode: navigate' -H 'Sec-Fetch-Dest: document' "$url/")" = 200 ] || fail "a cross-site navigation to / was refused"
[ "$(remote owner@example.com -H 'Sec-Fetch-Site: cross-site' -H 'Sec-Fetch-Mode: navigate' -H 'Sec-Fetch-Dest: iframe' "$url/")" = 403 ] || fail "a cross-site embed was admitted"
[ "$(code "$url/")" = 200 ] || fail "the local page was refused"
page=$(curl -s "$url/")
expect "$page" 'data-tailscale="ready"' "the status popover"
expect "$page" 'Allowed: owner@example.com' "who may open it"
expect "$page" '<svg class="ts-qr"' "the QR code"
# ---- tailscale.allow in user settings replaces the owner
printf '{"tailscale":{"allow":["ada@example.com"]}}' > "$work/user/settings.json"
[ "$(remote ada@example.com "$url/")" = 200 ] || fail "an allowed login was refused"
[ "$(remote owner@example.com "$url/")" = 403 ] || fail "the owner was admitted though not in tailscale.allow"
# ---- stop: only its own port is turned off; the registry keeps the port
post /api/tailscale '{}'
n=0; until grep -q 'serve --https=4748 off' "$work/fake/calls"; do n=$((n + 1)); [ $n -lt 200 ] || fail "no off call: $(cat "$work/fake/calls")"; sleep 0.05; done
grep -q 'reset' "$work/fake/calls" && fail "stop reset every mapping"
[ "$(remote ada@example.com "$url/")" = 403 ] || fail "admitted after stop"
grep -q "\"$work/project\":{\"port\":4748}" "$work/user/tailscale.json" || fail "the port was not kept: $(cat "$work/user/tailscale.json")"
# ---- a problem: no operator rights
echo 'Access denied: serve config denied' > "$work/fake/serve-fail"
post /api/tailscale '{}'
n=0; until curl -s "$url/api/tailscale-status" | grep -q 'not-operator'; do n=$((n + 1)); [ $n -lt 200 ] || fail "no not-operator state: $(curl -s "$url/api/tailscale-status")"; sleep 0.05; done
page=$(curl -s "$url/")
expect "$page" 'sudo tailscale set --operator=$USER' "the hint's command"
expect "$page" 'Check again' "Check again"
rm "$work/fake/serve-fail"
post /api/tailscale-retry '{}'
n=0; until curl -s "$url/api/tailscale-status" | grep -q '"state":"ready"'; do n=$((n + 1)); [ $n -lt 200 ] || fail "Check again did not recover"; sleep 0.05; done
# ---- a mapping someone else made on this port is a conflict, and stays
post /api/tailscale '{}'
n=0; until curl -s "$url/api/tailscale-status" | grep -q '"state":"disabled"'; do n=$((n + 1)); [ $n -lt 200 ] || fail "it did not stop"; sleep 0.05; done
printf '{"TCP":{"4748":{"HTTPS":true}},"Web":{"box.tail1.ts.net:4748":{"Handlers":{"/":{"Path":"/srv/files"}}}}}' > "$work/fake/serve.json"
: > "$work/fake/calls"
post /api/tailscale '{}'
n=0; until curl -s "$url/api/tailscale-status" | grep -q 'port-conflict'; do n=$((n + 1)); [ $n -lt 200 ] || fail "no port-conflict: $(curl -s "$url/api/tailscale-status")"; sleep 0.05; done
grep -q 'https=4748' "$work/fake/calls" && fail "a foreign mapping was touched: $(cat "$work/fake/calls")"
# ---- what dead owners left: a mapping to nothing goes, a live one and a kept port stay
printf '{"ports":{"%s":{"port":4748},"%s":{"port":4790,"owner":"999999:aa"},"/gone/folder":{"port":4791,"owner":"999999:bb"},"/a/preview":{"port":4792,"owner":"999999:cc","temporary":true},"/live":{"port":4793,"owner":"%s:dd"}}}' "$work/project" "$work/user" "$$" > "$work/user/tailscale.json"
printf '{"TCP":{"4790":{"HTTPS":true}},"Web":{"box.tail1.ts.net:4790":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:1"}}},"box.tail1.ts.net:4791":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:%s"}}},"box.tail1.ts.net:4793":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:1"}}}}}' "$port" > "$work/fake/serve.json"
post /api/tailscale-retry '{}'
n=0; until curl -s "$url/api/tailscale-status" | grep -q '"state":"ready"'; do n=$((n + 1)); [ $n -lt 200 ] || fail "it did not serve again"; sleep 0.05; done
grep -q 'https=4790 off' "$work/fake/calls" || fail "a dead owner's mapping stayed: $(cat "$work/fake/calls")"
grep -q 'https=4791 off\|https=4793 off' "$work/fake/calls" && fail "a mapping that still leads somewhere, or a live owner's, was removed"
reg=$(cat "$work/user/tailscale.json")
expect "$reg" "\"$work/user\":{\"port\":4790" "a project keeps its port"
expect "$reg" '"/live"' "a live owner stays"
printf '%s' "$reg" | grep -q '/gone/folder\|/a/preview' && fail "entries of gone folders and previews stayed: $reg"
[ ! -e "$work/user/tailscale.json.lock" ] || fail "the registry's lock stayed"
echo "tailscale: ok"
