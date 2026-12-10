#!/bin/sh
# Ultimate in Agel's conversations in the original's database: each host
# runs two turns (one with a shell call) against the scripted endpoint,
# exports its home as pi-durable SQLite (ultimate export-durable), and
# the export is checked with sqlite3, then imported into an empty home
# (ultimate import-durable) with the same turns. With REF set, the TypeScript Ultimate
# then opens the export as its own state.sqlite and takes a third turn on
# @ultimate: its request to the model must carry the two turns Agel ran
# and the shell call's result, and its database must hold its answer.
#
#   sh bench/ultimate-durable.sh                     # export and check
#   REF=~/src/ultimate sh bench/ultimate-durable.sh  # and continue it in the original (node 24+)
#   AGEL_HOST=... sh bench/ultimate-durable.sh        # one host (ultimate/tests/all.sh)
# Prints one JSON object per host; exits 1 on a failed check.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-durable.XXXXXX")
pids=""
stop() { for p in "$@"; do kill "$p" 2>/dev/null || true; done; for p in "$@"; do wait "$p" 2>/dev/null || true; done; }
tree() { echo "$1"; for c in $(pgrep -P "$1" 2>/dev/null); do tree "$c"; done; }
cleanup() { all=""; for p in $pids; do all="$all $(tree "$p")"; done; stop $all; sleep 0.5; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
rust="$root/target/release/agel-host"
lib="$root/ultimate/prelude.agel $root/ultimate/json.agel $root/ultimate/http.agel"
fail() { echo "durable: $*" >&2; exit 1; }
command -v sqlite3 >/dev/null || fail "sqlite3 is needed"

# shellcheck disable=SC2086
$rust $lib "$root/bench/model-endpoint.agel" -- 0 bash > "$work/endpoint.out" 2>&1 &
pids="$pids $!"
until grep -q '^endpoint:' "$work/endpoint.out" 2>/dev/null; do sleep 0.05; done
endpoint=$(sed -n 's/^endpoint: //p' "$work/endpoint.out")
control() { curl -s "${endpoint%/v1}/control/$1"; }
ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
project() {
  mkdir -p "$1"
  (cd "$1" && git init -q -b main && printf 'print("hi")\n' > main.py && git add -A &&
    git -c user.name=Bench -c user.email=bench@example.invalid commit -qm init)
}
q() { sqlite3 "$1" "$2"; }

reference() { # name dir db
  name=$1 d=$2 db=$3
  r="$d/ref"; mkdir -p "$r/pi" "$r/home/user/.ultimate"
  cp "$db" "$r/home/state.sqlite"
  printf '{"providers": {"scripted": {"baseUrl": "%s", "api": "openai-completions", "apiKey": "scripted", "models": [{"id": "scripted-1"}]}}}\n' "$endpoint" > "$r/pi/models.json"
  echo '{"defaultProvider": "scripted", "defaultModel": "scripted-1"}' > "$r/pi/settings.json"
  echo '{"onboarding": false}' > "$r/home/user/.ultimate/settings.json"
  port=${REF_PORT:-4798}
  (cd "$d/project" && env $(env | grep -oE '^(ANTHROPIC|CLAUDE|ULTIMATE)[A-Z_]*' | sed 's/^/-u /') \
    PI_CODING_AGENT_DIR="$r/pi" ULTIMATE_HOME="$r/home" ULTIMATE_USER_HOME="$r/home/user" ULTIMATE_MODEL=scripted/scripted-1 \
    node "$REF/bin/ultimate.ts" "$d/project" --port "$port" --no-open > "$r/server.out" 2>&1) &
  rpid=$!; pids="$pids $rpid"
  url="http://127.0.0.1:$port"; n=0
  until [ "$(curl -s -o /dev/null -w '%{http_code}' "$url/")" = 200 ]; do
    n=$((n + 1)); [ $n -lt 1200 ] || { tail -20 "$r/server.out" >&2; fail "$name: the original did not start on the export"; }
    sleep 0.05
  done
  standing=$(q "$db" "select json_extract(content, '\$.ultimate') from document_revisions r join documents d on d.id = r.document_id where d.kind = 'ultimate.standing-agents'")
  control text > /dev/null; control stats > /dev/null
  code=$(curl -s -o "$r/submit.out" -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{"text":"Turn C"}' "$url/api/conversations/$standing/submit")
  [ "$code" = 202 ] || fail "$name: submit to #$standing answered $code: $(cat "$r/submit.out")"
  n=0
  until control last | grep -q 'Turn C'; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "$name: the original sent no model request for Turn C"
    sleep 0.05
  done
  control last > "$r/request.json"
  for want in 'Turn A' 'Turn B' 'Turn C' '"tool_call_id"' 'Done.'; do
    grep -q "$want" "$r/request.json" || fail "$name: the original's request lacks $want"
  done
  n=0
  until [ "$(q "$r/home/state.sqlite" "select count(*) from entries where conversation_id = $standing and json_extract(record, '\$.kind') = 'pi.assistant'" 2>/dev/null || echo 0)" -gt "$assistants" ]; do
    n=$((n + 1)); [ $n -lt 600 ] || fail "$name: the original's database has no new answer"
    sleep 0.05
  done
  stop $(tree "$rpid")
  echo "\"continued\":true,\"requestBytes\":$(wc -c < "$r/request.json" | tr -d ' ')"
}

host() { # name host
  name=$1 h=$2
  d="$work/$name"; project "$d/project"; mkdir -p "$d/user"
  printf '{"openai": {"baseUrl": "%s"}, "piCatalogUrl": "off"}\n' "$endpoint" > "$d/user/settings.json"
  control bash > /dev/null
  AGEL_HOST="$h" "$root/ultimate/ultimate" run --provider openai --project "$d/project" --home "$d/home" --user-dir "$d/user" \
    --input "Turn A" --input "Turn B" > "$d/run.out" 2>&1 || { tail -20 "$d/run.out" >&2; fail "$name: run failed"; }
  db="$d/state.sqlite"; t0=$(ms)
  AGEL_HOST="$h" "$root/ultimate/ultimate" export-durable "$db" --project "$d/project" --home "$d/home" --user-dir "$d/user" > "$d/export.out" 2>&1 ||
    { cat "$d/export.out" >&2; fail "$name: export failed"; }
  took=$(( $(ms) - t0 ))
  [ "$(q "$db" 'pragma integrity_check')" = ok ] || fail "$name: integrity check failed"
  [ "$(q "$db" 'select version from durable_schema')" = 3 ] || fail "$name: schema version"
  users=$(q "$db" "select count(*) from entries where json_extract(record, '\$.kind') = 'pi.user'")
  assistants=$(q "$db" "select count(*) from entries where json_extract(record, '\$.kind') = 'pi.assistant'")
  results=$(q "$db" "select count(*) from entries where json_extract(record, '\$.kind') = 'pi.tool-result'")
  [ "$users" -ge 2 ] && [ "$assistants" -ge 2 ] && [ "$results" -ge 1 ] || fail "$name: entries $users/$assistants/$results"
  call=$(q "$db" "select json_extract(record, '\$.model[0].toolCallId') from entries where json_extract(record, '\$.kind') = 'pi.tool-result' limit 1")
  [ "$(q "$db" "select count(*) from entries where json_extract(record, '\$.kind') = 'pi.assistant' and record like '%\"id\":\"$call\"%'")" = 1 ] ||
    fail "$name: no assistant entry makes call $call"
  ids=$(q "$db" "select (select count(*) from record_ids) = (select count(*) from conversations) + (select count(*) from documents) + (select count(*) from entries)")
  [ "$ids" = 1 ] || fail "$name: record_ids does not cover every record"
  # and back: imported into an empty home, the same turns
  AGEL_HOST="$h" "$root/ultimate/ultimate" import-durable "$db" --project "$d/project" --home "$d/home2" --user-dir "$d/user" --quiet > "$d/import.out" 2>&1 ||
    { cat "$d/import.out" >&2; fail "$name: import failed"; }
  for role in user:$users assistant:$assistants tool:$results; do
    got=$(grep -c " entry-at [0-9]* [0-9]* ${role%%:*} " "$d/home2/journal.agel" || true)
    [ "$got" = "${role#*:}" ] || fail "$name: imported $got ${role%%:*} entries, exported ${role#*:}"
  done
  grep -q '(("[^"]*" (bash "true")))' "$d/home2/journal.agel" || fail "$name: the imported call"
  AGEL_HOST="$h" "$root/ultimate/ultimate" replay --project "$d/project" --home "$d/home2" --user-dir "$d/user" --quiet > "$d/replay.out" 2>&1 ||
    { cat "$d/replay.out" >&2; fail "$name: the imported journal does not replay"; }
  more=""
  if [ -n "${REF:-}" ]; then more=",$(reference "$name" "$d" "$db")"; fi
  echo "{\"server\":\"$name\",\"exportMs\":$took,\"bytes\":$(wc -c < "$db" | tr -d ' '),\"users\":$users,\"assistants\":$assistants,\"toolResults\":$results$more}"
}

# AGEL_HOST: that host only (the test suite); else both
if [ -n "${AGEL_HOST:-}" ]; then host agel "$AGEL_HOST"; exit 0; fi
case "${ONLY:-agel-rust}" in agel-rust) host agel-rust "$rust" ;; esac
case "${ONLY:-agel-nim}" in agel-nim) host agel-nim "$root/seeds/nim/agel host" ;; esac
