#!/bin/sh
# Model families on the scripted provider.
#   - Headless: with the tiny family on a scripted model, the scenario's
#     scout subagent (family: tiny) records its family and runs on tiny's
#     model and thinking, and the summaries feature (tiny) runs there too;
#     families that name a provider without a login (fast on ChatGPT) leave
#     the starter's model; none of it lands in the UI change log.
#   - Web: the Families dialog adds a family, saves a family's model,
#     thinking and color into model-families.json (this project's entry,
#     and the first save as "recent"), moves a feature, removes the family,
#     and picking a family in the model dialog sets the model and effort.
#
#   sh ultimate/tests/families.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/families.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-families.XXXXXX")
pids=
cleanup() {
  for p in $pids; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done || true
  [ -n "${KEEP:-}" ] || rm -rf "$work"
}
trap cleanup EXIT
export ULTIMATE_TODAY=2026-01-01 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$work/project" "$work/user" "$HOME"
(
  cd "$work/project"
  git init -q -b main
  printf '#!/bin/sh\necho hello\n' > hello.sh
  printf 'out=$(NAME=Ada sh hello.sh)\n[ "$out" = "Hello, Ada!" ] || { echo "got: $out"; exit 1; }\necho check ok\n' > check.sh
  git add -A && git -c user.name=t -c user.email=t@example.com commit -qm init
)
fail() { echo "families: FAIL: $*"; for f in "$work"/*.out "$work"/out.txt; do [ -f "$f" ] && { echo "--- $f"; tail -30 "$f"; }; done; exit 1; }
printf '{"lander": {"checks": ["sh check.sh"]}, "modelFamilies": {"families": {"tiny": {"model": "scripted/tiny-model", "thinking": "low"}}}}\n' > "$work/user/settings.json"
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/run" --user-dir "$work/user" \
  --script "$here/summaries/script.agel" --input "Make hello.sh greet people by name." > "$work/out.txt" 2>&1 || fail "the run failed"
j="$work/run/journal.agel"
scout=$(sed -n 's/^([0-9]* conv \([0-9]*\) subagent "scout" .*/\1/p' "$j" | head -1)
[ -n "$scout" ] || fail "no scout"
grep -q "choose \"family:$scout\" \"tiny\"" "$j" || fail "the scout's family was not recorded"
grep -q "choose \"model:$scout\" \"scripted/tiny-model\"" "$j" || fail "the scout does not run on tiny's model"
grep -q "choose \"effort:$scout\" \"low\"" "$j" || fail "the scout does not think at tiny's level"
side=$(sed -n 's/^([0-9]* conv \([0-9]*\) internal "summary" .*/\1/p' "$j" | head -1)
grep -q "choose \"model:$side\" \"scripted/tiny-model\"" "$j" || fail "summaries do not run on the tiny family"
grep -q 'ui-changed' "$j" && fail "family choices landed in the UI change log"
grep -q "landed on main" "$j" || fail "the scenario did not finish"

wait_for() {
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 300 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
printf '{}' > "$work/user/settings.json"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "$work/project" \
  --home "$work/web-home" --user-dir "$work/user" --provider scripted --script "$here/summaries/script.agel" > "$work/web.out" 2>&1 &
pids="$pids $!"
n=0; until grep -q '^Ultimate: http' "$work/web.out" 2>/dev/null; do n=$((n+1)); [ $n -lt 100 ] || fail "the server did not start"; sleep 0.1; done
url=$(sed -n 's/^Ultimate: //p' "$work/web.out" | head -1)
curl -s -N --max-time 60 "$url/events" > "$work/events" &
pids="$pids $!"
wait_for 'event: hello' "$work/events"
sid=$(grep -m1 -A1 'event: hello' "$work/events" | sed -n 's/^data: //p')
post() {
  body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/")
  code=$(curl -s --max-time 10 -o "$work/last-post" -w '%{http_code}' -H 'Content-Type: application/json' -d "$body" "$url$1")
  case "$code" in 2*) ;; *) fail "POST $1 answered $code: $(cat "$work/last-post")" ;; esac
}
f="$work/user/model-families.json"
post /api/dialog '{"name": "families"}'
wait_for 'Model families' "$work/events"
wait_for '@scout' "$work/events"
post /api/family-add '{"family-name": "docs"}'
wait_for '"docs":{}' "$f"
grep -q '"recent":{"families":{"docs":{}}' "$f" || fail "the first save is not also recent ($(cat "$f"))"
post /api/family-set '{"family": "fast", "model": "scripted/fast-model", "thinking": "high", "color": "teal"}'
wait_for '"fast":{"model":"scripted/fast-model","thinking":"high","color":"teal"}' "$f"
post /api/family-assign '{"feature": "preview", "family": "docs"}'
wait_for '"assign":{"preview":"docs"}' "$f"
post /api/family-remove '{"family": "docs"}'
n=0; while sed 's/.*"projects"//' "$f" | grep -q '"docs"'; do n=$((n+1)); [ $n -lt 100 ] || fail "docs was not removed"; sleep 0.05; done
post /api/family-remove '{"family": "review"}'
sed 's/.*"projects"//' "$f" | grep -q '"review"' && fail "a built-in family was removed"
post /api/set-model '{"conversation": "2", "family": "fast", "model": "*", "effort": "*"}'
wait_for 'choose "model:2" "scripted/fast-model"' "$work/web-home/journal.agel"
wait_for 'choose "effort:2" "high"' "$work/web-home/journal.agel"
wait_for 'choose "family:2" "fast"' "$work/web-home/journal.agel"
echo "families: ok (definitions, summaries, dialog, model picker)"
