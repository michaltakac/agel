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
  serve) if [ -f "$TS_FAKE/serve-fail" ]; then cat "$TS_FAKE/serve-fail" >&2; exit 1; fi ;;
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
echo "tailscale: ok"
