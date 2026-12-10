#!/bin/sh
# A landing pushes, as the original's workspaces.landed notification.
#   sh ultimate/tests/push-landed.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/push-landed.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-push-landed.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "push-landed: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4839)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/push-landed-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
j="$work/home/journal.agel"
send() { curl -s --max-time 30 -o /dev/null -H 'Content-Type: application/json' -d "{\"text\": \"$1\", \"mode\": \"steer\"}" "$url/api/submit" || true; }
answer() { # call, then approve or the reply text
  if [ "$2" = approve ]; then printf '{"conversation": 2, "call": "%s", "approve": true}' "$1" > "$work/body"
  else printf '{"conversation": 2, "call": "%s", "text": "%s"}' "$1" "$2" > "$work/body"; fi
  curl -s --max-time 30 -o "$work/answer" -w '%{http_code}' -H 'Content-Type: application/json' --data-binary @"$work/body" "$url/api/push-answer"
}
expect() { printf '%s' "$1" | grep -qF -- "$2" || fail "$3"; }

curl -s -o /dev/null -H 'Content-Type: application/json' -d '{"key": "ext:push", "value": true}' "$url/api/choose"
lport=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
python3 -c '
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        open(sys.argv[2], "a").write(self.headers.get("Topic", "") + "\n")
        self.send_response(201); self.end_headers()
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()' "$lport" "$work/pushes" &
lpid=$!
trap 'kill $lpid 2>/dev/null; wait $lpid 2>/dev/null || true; cleanup' EXIT
sleep 0.5
curl -s -o /dev/null -H 'Content-Type: application/json' -d "{\"subscription\": {\"endpoint\": \"http://127.0.0.1:$lport/sub\"}, \"origin\": \"$url\"}" "$url/api/push-subscribe"
wait_for '^test$' "$work/pushes"
send "Add b.txt."
wait_for '^landed-3$' "$work/pushes"
wait_for 'no more replies' "$j"
echo "push-landed: ok"
