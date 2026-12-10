#!/bin/sh
# Presence, as the original's: a face per other person (initials on a
# colour of their own) in the title bar and on the row they look at, the
# tooltip naming where they are, idle while every page of theirs is hidden,
# grouped by Tailscale login, never your own face.
#   sh ultimate/tests/presence.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/presence.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-presence.XXXXXX")
pid=""
cleanup() { [ -n "$pid" ] && { kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; } || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; return 0; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "presence: FAIL: $*"; tail -30 "$work/out"; exit 1; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init)
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])' 2>/dev/null || echo 4833)
url="http://127.0.0.1:$port"
USER=mira AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" \
  --home "$work/home" --user-dir "$work/user" --provider scripted --script "$here/ext/health-script.agel" > "$work/out" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n + 1)); [ $n -lt 300 ] || fail "server did not start"; sleep 0.1; done
expect() { printf '%s' "$1" | grep -qF -- "$2" || fail "$3"; }
absent() { printf '%s' "$1" | grep -qF -- "$2" && fail "$3"; true; }

# nobody else: no faces
absent "$(curl -s "$url/")" 'presence-face' "a face with no one else here"
# my own second tab is not someone else
curl -s -N --max-time 100 "$url/events?c=2" > "$work/mine" &
wait_for 'event: hello' "$work/mine"
absent "$(curl -s "$url/")" 'presence-face' "my own other tab shows as a face"
# Ada opens the standing conversation from her phone
curl -s -N --max-time 100 -H 'Tailscale-User-Login: ada@example.com' -H 'Tailscale-User-Name: Ada Lovelace' "$url/events?conversation=2" > "$work/ada" &
ada_pid=$!
wait_for 'event: hello' "$work/ada"
ada=$(grep -m1 -A1 'event: hello' "$work/ada" | sed -n 's/^data: //p')
n=0; until curl -s "$url/" | grep -q 'data-presence="1"'; do n=$((n + 1)); [ $n -lt 100 ] || break; sleep 0.05; done
page=$(curl -s "$url/")
expect "$page" 'data-presence="1"' "one other person in the title bar: $(printf "%s" "$page" | grep -o "presence-[a-z]*[^>]*>" | head -5)"
expect "$page" 'data-person="ada@example.com" title="Ada Lovelace · #2' "Ada's face says where she is"
expect "$page" '>AL</span>' "Ada's initials"
expect "$page" 'class="presence-face sm" data-person="ada@example.com"' "Ada's face on the row she looks at"
# Ada sees this machine's user, not herself
adapage=$(curl -s -H 'Tailscale-User-Login: ada@example.com' -H 'Tailscale-User-Name: Ada Lovelace' "$url/?conversation=2")
expect "$adapage" 'data-person="local" title="mira · ' "the shared view is named after this machine's user"
absent "$adapage" 'data-person="ada@example.com"' "Ada sees her own face"
# Ada's page hides: idle and faded
curl -s -o /dev/null -H 'Content-Type: application/json' -d "{\"hidden\": true, \"stream\": \"$ada\"}" "$url/api/presence"
n=0; until curl -s "$url/" | grep -q 'presence-face idle" data-person="ada@example.com"'; do n=$((n + 1)); [ $n -lt 100 ] || fail "Ada did not go idle"; sleep 0.05; done
expect "$(curl -s "$url/")" 'Ada Lovelace · idle' "the tooltip says idle"
# Ada closes her page: gone
kill "$ada_pid" 2>/dev/null || true
n=0; while curl -s "$url/" | grep -q 'data-person="ada@example.com"'; do n=$((n + 1)); [ $n -lt 200 ] || fail "Ada's face stayed after she left"; sleep 0.05; done
echo "presence: ok"
