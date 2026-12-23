# Shared by the tests that source it: the host, a scratch folder with its
# own HOME (never the user's logins), a git project, and a web server driven
# with curl. Set `name` before sourcing.
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/ultimate-$name.XXXXXX")" && pwd -P)
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
export GIT_AUTHOR_NAME=Agel GIT_AUTHOR_EMAIL=agel@example.invalid
export GIT_COMMITTER_NAME=Agel GIT_COMMITTER_EMAIL=agel@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$HOME" "$work/project" "$work/user/agents"
( cd "$work/project" && git init -q -b main && echo hi > hello.txt && git add -A && git commit -qm init )
server=""; stream=""
stop_web() {
  [ -n "$stream" ] && { kill "$stream" 2>/dev/null; wait "$stream" 2>/dev/null; } || true
  # a supervisor's core is its child
  if [ -n "$server" ] && [ -n "${launcher:-}" ]; then
    kids=$(pgrep -P "$server" || true); kill "$server" 2>/dev/null || true
    for k in $kids; do kill "$k" 2>/dev/null || true; done
  fi
  [ -n "$server" ] && { kill "$server" 2>/dev/null; wait "$server" 2>/dev/null; } || true
  stream=""; server=""
}
cleanup() { stop_web; if [ -n "${KEEP:-}" ]; then echo "kept $work"; else rm -rf "$work"; fi; }
trap cleanup EXIT
fail() { echo "$name: FAIL: $*"; for f in "$work/out.txt" "$work/server.out"; do [ -f "$f" ] && { echo "--- $f"; tail -40 "$f"; }; done; exit 1; }
j="$work/home/journal.agel"
# run SCRIPT [options]: the inputs until idle, output in out.txt
run() {
  script=$1; shift
  AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" --user-dir "$work/user" \
    --script "$script" "$@" > "$work/out.txt" 2>&1 || fail "run failed"
}
# start_web SCRIPT [options]: sets url, sid and the event file
start_web() {
  script=$1; shift
  : > "$work/server.out"
  AGEL_HOST="$host" "$root/ultimate/${launcher:-ultimate}" web --port 0 --no-open --project "$work/project" --home "$work/home" \
    --user-dir "$work/user" --provider scripted --script "$script" "$@" >> "$work/server.out" 2>&1 &
  server=$!
  wait_for '^Ultimate: http' "$work/server.out"
  url=$(sed -n 's/^Ultimate: //p' "$work/server.out" | tail -1)
  open_page 'c=2'
}
open_page() {
  [ -n "$stream" ] && { kill "$stream" 2>/dev/null || true; wait "$stream" 2>/dev/null || true; }
  : > "$work/events"
  curl -s -N --max-time 600 "$url/events?$1" > "$work/events" &
  stream=$!
  wait_for 'event: hello' "$work/events"
  sid=$(grep -m1 -A1 'event: hello' "$work/events" | sed -n 's/^data: //p')
}
wait_for() { # pattern file [tries of 50 ms]
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt "${3:-600}" ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
wait_count() { # pattern file count
  n=0
  until [ "$(grep -c -- "$1" "$2" 2>/dev/null || true)" -ge "$3" ]; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for $3 of '$1' in $(basename "$2")"; sleep 0.05
  done
}
get() { curl -s --max-time 120 "$url$1"; }
post() { # path json
  body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/; s/^{, /{/")
  code=$(curl -s --max-time 120 -o "$work/last-post" -w '%{http_code}' -H 'Content-Type: application/json' -d "$body" "$url$1") || true
  case "$code" in 2*) ;; *) fail "POST $1 answered $code: $(cat "$work/last-post")" ;; esac
}
say_to() { post /api/submit "{\"text\": \"$2\", \"conversation\": $1, \"mode\": \"steer\"}"; }
has() { # text pattern what
  grep -q -- "$2" <<EOF || fail "$3: no '$2'"
$1
EOF
}
hasnt() { if printf '%s' "$1" | grep -- "$2" > /dev/null; then fail "$3: found '$2'"; fi; }
page_has() { # path pattern: the page shows it within a while
  n=0
  until get "$1" | grep -- "$2" > /dev/null; do
    n=$((n + 1)); [ $n -lt 300 ] || fail "$1 never showed '$2'"; sleep 0.2
  done
}
injournal() { grep -q -- "$1" "$j" || fail "$2: no '$1' in the journal"; }
