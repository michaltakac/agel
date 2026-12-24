#!/bin/sh
# ShowMe's tester half (the original's): the tester agent's showme_verdict
# writes a verdict card into the conversation that started it, with its
# clips, moments and routes; the rerun after a fix names the earlier card and
# pairs before with after; a verdict without its evidence, outside the
# recordings or from an agent nobody started is refused; the model never
# reads the card. The clips here are stand-ins: no browser and no video
# model runs.
#
#   sh ultimate/tests/verdict.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/verdict.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-verdict.XXXXXX"); work=$(cd "$work" && pwd -P)
pid=""
trap 'st=$?; [ -z "$pid" ] || { kill $pid; wait $pid; } 2>/dev/null || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; exit $st' EXIT
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
fail() { tail -40 "$work/out.txt" 2>/dev/null || true; echo "verdict: FAIL: $*"; exit 1; }
mkdir -p "$work/project" "$work/user" "$work/home/recordings" "$HOME"
for c in before after; do printf '%s clip' "$c" > "$work/home/recordings/$c.webm"; done
sed "s|HOME|$work/home|g" "$here/verdict/script.agel" > "$work/script.agel"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --provider scripted --script "$work/script.agel" > "$work/out.txt" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n+1)); [ $n -lt 1200 ] || fail "server did not start"; sleep 0.1; done
curl -s -H 'Content-Type: application/json' -d '{"conversation": 2, "text": "Does the menu jump?"}' "$url/api/submit"
j="$work/home/journal.agel"
wait_for() { n=0; until grep -q -- "$1" "$j"; do n=$((n+1)); [ $n -lt 1800 ] || fail "timed out waiting for '$1'"; sleep 0.1; done; }
wait_for 'saw 1.2 the menu: '
card=$(python3 "$here/threads/entry-of.py" "$j" ' 2 verdict ')
[ "$card" = 8 ] || fail "the first card is entry $card; the script's before is 8"
[ "$(grep -c ' 2 verdict ' "$j")" = 2 ] || fail "not two cards"
grep -q 'showme_verdict is not one of your tools' "$j" || fail "an agent nobody started made a card"
grep -q 'fixed is the verdict of a rerun after a fix' "$j" || fail "fixed without before"
grep -q 'is not a verdict card in #2' "$j" || fail "a before that is no card"
grep -q 'showme_verdict needs the routes you tried' "$j" || fail "a verdict without routes"
grep -q 'Only browser recordings and composer attachments can be watched' "$j" || fail "a clip outside the recordings"
grep -q 'saw 1.2 the menu: no' "$j" || fail "the model read the card"
curl -s "$url/?conversation=2" > "$work/page"
has() { grep -q -- "$1" "$work/page" || fail "$2 is not on the page"; }
has 'data-showme-verdict="hit"' "the first card"
has 'A user can hit this' "its headline"
has '375 px · sidebar closed' "the clip's layout"
has "data-clip=\"$work/home/recordings/before.webm\" data-at=\"1.2\"" "the clip opened at its moment"
has '1.2–1.4 s</span> the menu jumps left' "the moment"
has 'a white flash' "the unexpected moment"
has 'Route tried' "the route"
has 'Fixed: the rerun no longer hits it' "the second card"
has '<b>Before</b>' "the earlier clip beside the new one"
clip=$(curl -s -H 'Content-Type: application/json' -d "{\"path\": \"$work/home/recordings/after.webm\"}" "$url/api/clip")
printf '%s' "$clip" | grep -q "\"mime\":\"video/webm\",\"data\":\"$(printf 'after clip' | base64)\"" || fail "the clip's bytes: $clip"
[ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d "{\"path\": \"$j\"}" "$url/api/clip")" = 404 ] || fail "a file outside the recordings was served"
echo "verdict: ok"
