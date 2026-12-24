# Shared by the tests that source it (name=... first): a work directory with
# its own HOME, a git project, servers with one event stream each, and waits.
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-$name.XXXXXX")
work=$(cd "$work" && pwd -P)
pids=""
cleanup() {
  for p in $pids; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done || true
  pkill -f "$work/" 2>/dev/null || true
  [ -n "${KEEP:-}" ] || { sleep 0.2; rm -rf "$work"; } || true
  return 0
}
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A && git commit -qm init)

fail() { echo "$name: FAIL: $*"; for f in "$work"/*.out; do [ -f "$f" ] && { echo "--- $f"; tail -20 "$f"; }; done; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 2400 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
until_ok() { # what command...
  what=$1; shift; n=0
  until "$@"; do n=$((n + 1)); [ $n -lt 900 ] || fail "$what"; sleep 0.1; done
}
expect() { printf '%s' "$1" 2>/dev/null | grep -qF -- "$2" || fail "$3: no '$2'"; }
refuse() { if printf '%s' "$1" 2>/dev/null | grep -qF -- "$2"; then fail "$3: '$2'"; fi; }
start_server() { # server name, then ultimate args; its url goes in $url
  sname=$1; shift
  : > "$work/$sname.out"
  AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "${project:-$work/project}" \
    --home "$work/$sname-home" --user-dir "$work/user" --provider scripted "$@" > "$work/$sname.out" 2>&1 &
  server_pid=$!
  pids="$pids $server_pid"
  wait_for '^Ultimate: http://127' "$work/$sname.out"
  url=$(sed -n 's/^Ultimate: //p' "$work/$sname.out" | head -1)
  j="$work/$sname-home/journal.agel"
}
open_stream() { # file; the page's id goes in $sid
  curl -s -N --max-time 3000 "$url/events" > "$1" &
  pids="$pids $!"
  wait_for 'event: hello' "$1"
  sid=$(grep -m1 -A1 'event: hello' "$1" | sed -n 's/^data: //p')
}
post() { # path json; the answer's body goes in $work/last, its code in $code
  body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/; s/{, /{/")
  code=$(curl -s --max-time 120 -o "$work/last" -w '%{http_code}' -H 'Content-Type: application/json' -d "$body" "$url$1") || true   # a slow answer still arrived; the waits decide
}
page() { curl -s "$url/${1:-}"; }
