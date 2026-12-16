#!/bin/sh
# The sidebar shows agents at work as the original does: @ultimate's own
# subagents under it with their state (done ✓ in green), a flight row per
# branch with its status dot, a coloured state word and a numbers line, and
# a working branch pulsing while its command runs.
#   sh ultimate/tests/sidebar-agents.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/sidebar-agents.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-rowmenu.XXXXXX")
pid=""
sse=""
cleanup() { [ -n "$sse" ] && kill "$sse" 2>/dev/null; [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "sidebar-agents: FAIL: $*"; tail -30 "$work/out"; exit 1; }
expect() { grep -q -- "$2" <<EOF || fail "$3: no '$2'"
$1
EOF
}
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4817)
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/sidebar-agents-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
j="$work/home/journal.agel"
curl -s -N --max-time 300 "$url/events?c=2" > "$work/events" &
sse=$!
wait_for 'event: hello' "$work/events"
sid=$(grep -m1 -A1 'event: hello' "$work/events" | sed -n 's/^data: //p')
post() { # path json, as the page the event stream opened
  body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/; s/{, /{/")
  curl -s --max-time 30 -o "$work/last-post" -H 'Content-Type: application/json' -d "$body" "$url$1" || true
}

# ---- the branch runs and leaves b.txt uncommitted in its checkout
post /api/submit '{"text": "Get a review, then start the monthly report.", "mode": "steer"}'
wait_for 'a.txt looks fine.' "$j"
wait_for 'Started the branch.' "$j"
wait_for 'sleep 4' "$j"
page=$(curl -s "$url/")
expect "$page" 'data-standing-subagents' "the Sub-agents fold under @ultimate"
expect "$page" 'Sub-agents <span' "its label"
expect "$page" 'data-child-row="3"' "the reviewer under @ultimate"
expect "$page" 'text-foreground/85">reviewer' "the role on the child row"
expect "$page" 'text-success">✓</span>' "a finished subagent's check mark"
expect "$page" 'text-success">done</span>' "its state word in green"
expect "$page" 'data-flight-row' "the branch's flight row"
expect "$page" 'data-dot="working"' "the working branch's pulsing dot"
expect "$page" 'animate-pulse-dot bg-brand' "brand pulse"
expect "$page" 'data-agent-state=' "a state word on the flight row"
expect "$page" 'class="shrink-0 text-brand"' "the working state in brand"
wait_for 'Wrote b.txt.' "$j"
n=0; until curl -s "$url/" | grep -q 'data-activity-line'; do n=$((n + 1)); [ $n -lt 100 ] || fail "no numbers line"; sleep 0.1; done
page=$(curl -s "$url/")
expect "$page" '2 turns · 1 call' "turns and calls on the numbers line"
printf '%s' "$page" | grep -q 'data-dot="working"' && fail "the branch still pulses after it finished"
expect "$page" 'data-agent-state="idle"' "the finished branch reads idle"
echo "sidebar-agents: ok"
