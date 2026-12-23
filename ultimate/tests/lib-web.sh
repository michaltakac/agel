# Shared by the web tests: a scratch project and one server on the scripted
# provider, with HOME and Pi's directory in the scratch folder. A test sets
# `name`, sources this, prepares "$work/project", then calls start SCRIPT.
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/ultimate-$name.XXXXXX")" && pwd -P)
pid="" sse="" sid=""
stop_server() {
  [ -n "$sse" ] && { kill "$sse" 2>/dev/null; wait "$sse" 2>/dev/null; } || true
  [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true
  pid="" sse="" sid=""
}
cleanup() { stop_server; if [ -n "${KEEP:-}" ]; then echo "kept $work"; else rm -rf "$work"; fi; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$work/project" "$work/user" "$HOME"
j="$work/home/journal.agel"
fail() { echo "$name: FAIL: $*"; tail -20 "$work/out" 2>/dev/null; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05; done
}
expect() { printf '%s\n' "$1" > "$work/text"; grep -q -- "$2" "$work/text" || fail "$3: no '$2'"; }
refuse() { printf '%s\n' "$1" > "$work/text"; if grep -q -- "$2" "$work/text"; then fail "$3: found '$2'"; fi; }
as_git() { git -c user.name=t -c user.email=t@example.com "$@"; }
start() { # script [options]: the server, on a free port
  script=$1; shift
  : > "$work/out"
  AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "$work/project" \
    --home "$work/home" --user-dir "$work/user" --provider scripted --script "$script" "$@" >> "$work/out" 2>&1 &
  pid=$!
  wait_for '^Ultimate: http' "$work/out"
  url=$(sed -n 's/^Ultimate: //p' "$work/out" | head -1)
}
watch() { # [query]: opens a page's event stream; its events go to $work/events
  [ -n "$sse" ] && { kill "$sse" 2>/dev/null; wait "$sse" 2>/dev/null; } || true
  : > "$work/events"
  curl -s -N --max-time 600 "$url/events${1:-}" >> "$work/events" &
  sse=$!
  wait_for 'event: hello' "$work/events"
  sid=$(grep -m1 -A1 'event: hello' "$work/events" | sed -n 's/^data: //p')
}
get() { curl -s --max-time 120 "$url$1"; }
post() { # path json: as the watched page
  body=$2
  if [ -n "$sid" ]; then if [ "$2" = "{}" ]; then body="{\"stream\": \"$sid\"}"; else body="{\"stream\": \"$sid\", ${2#?}"; fi; fi
  curl -s --max-time 120 -o "$work/last-post" -H 'Content-Type: application/json' -d "$body" "$url$1" || true
}
say() { post /api/submit "{\"text\": \"$1\", \"mode\": \"steer\"}"; }
quiet() { get /api/state > "$work/state"; grep -q '"busy": *0' "$work/state" && ! grep -q '"state": *"working"' "$work/state"; }
idle() { n=0; until quiet && sleep 0.3 && quiet; do n=$((n + 1)); [ $n -lt 600 ] || fail "still busy"; sleep 0.05; done; }
turns() { grep -c "entry-at [0-9]* $1 assistant " "$j" || true; }
# A script whose agent has already given N replies goes on with FILE's.
go_on() { # agent replies-given file
  { echo "($1"; i=0; while [ $i -lt "$2" ]; do echo '"-"'; i=$((i + 1)); done; cat "$3"; echo ")"; } > "$work/next.agel"
}
eventually() { # path pattern what: the page shows it within a while
  n=0
  until get "$1" > "$work/text" && grep -q -- "$2" "$work/text"; do n=$((n + 1)); [ $n -lt 60 ] || fail "$3: no '$2'"; sleep 0.5; done
  page=$(cat "$work/text")
}
