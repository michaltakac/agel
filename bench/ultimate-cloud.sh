#!/bin/sh
# Cloud backups: Ultimate in Agel (Rust host, Nim host) against the
# TypeScript Ultimate, all backing up to the same local Worker
# (bench/model-endpoint.agel speaks the protocol) after the same 20 turns:
#
#   backup      three Back up now in a row: wall time from the request to the
#               committed backup, bytes before compression, bytes uploaded
#   restore     with the server stopped: a verifying dry run, then a full
#               restore into a fresh home; with REF, the original's own
#               restore (scripts/restore.ts) also takes each Agel backup,
#               and Ultimate in Agel restores the original's
#
#   sh bench/ultimate-cloud.sh                     # Agel hosts only
#   REF=~/src/ultimate sh bench/ultimate-cloud.sh  # and the TypeScript Ultimate (node 24+, pnpm install done)
# Prints one JSON object per line.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
turns=${TURNS:-20}
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-cloud-bench.XXXXXX")
pids=""
tree() { echo "$1"; for c in $(pgrep -P "$1" 2>/dev/null); do tree "$c"; done; }
stop() { for p in "$@"; do kill "$p" 2>/dev/null || true; done; for p in "$@"; do wait "$p" 2>/dev/null || true; done; }
cleanup() { all=""; for p in $pids; do all="$all $(tree "$p")"; done; stop $all; sleep 0.5; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir"; mkdir -p "$HOME"
rust="$root/target/release/agel-host"
lib="$root/ultimate/prelude.agel $root/ultimate/json.agel $root/ultimate/http.agel"

# shellcheck disable=SC2086
$rust $lib "$root/bench/model-endpoint.agel" -- 0 text > "$work/endpoint.out" 2>&1 &
pids="$pids $!"
until grep -q '^endpoint:' "$work/endpoint.out" 2>/dev/null; do sleep 0.05; done
endpoint=$(sed -n 's/^endpoint: //p' "$work/endpoint.out")
base=${endpoint%/v1}
worker="ws://${base#http://}"
# With REF, every server backs up to the reference's own stand-in for the
# Worker (extensions/cloud/test/cloud-stub.ts, served over HTTP): it takes
# the reference's binary objects, which the Agel Worker stub cannot hold.
if [ -n "${REF:-}" ]; then
  node --input-type=module -e "
    import http from 'node:http'
    import { cloudStub, CLOUD } from '$REF/extensions/cloud/test/cloud-stub.ts'
    const stub = cloudStub('cloud-token')
    const server = http.createServer(async (req, res) => {
      const chunks = []; for await (const c of req) chunks.push(c)
      const body = ['GET', 'HEAD'].includes(req.method) ? undefined : Buffer.concat(chunks)
      const r = await stub.fetch(CLOUD + req.url, { method: req.method, headers: req.headers, body })
      res.writeHead(r.status, Object.fromEntries(r.headers)); res.end(Buffer.from(await r.arrayBuffer()))
    })
    server.listen(0, '127.0.0.1', () => console.log('worker: ws://127.0.0.1:' + server.address().port))
  " > "$work/worker.out" 2>&1 &
  pids="$pids $!"
  n=0; until grep -q '^worker:' "$work/worker.out" 2>/dev/null; do n=$((n + 1)); [ $n -lt 200 ] || { cat "$work/worker.out" >&2; exit 1; }; sleep 0.05; done
  worker=$(sed -n 's/^worker: //p' "$work/worker.out")
fi
token=cloud-token key=correct-horse-battery

ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
project() { # dir repo
  mkdir -p "$1"
  (cd "$1" && git init -q -b main && printf 'print("hi")\n' > main.py && git add -A &&
    git -c user.name=Bench -c user.email=bench@example.invalid commit -qm init &&
    git remote add origin "git@github.com:bench/$2.git" && git branch ultimate/work)
}
client() {
  # shellcheck disable=SC2086
  $rust $lib "$root/bench/client-shim.agel" "$root/ultimate/openai.agel" "$root/bench/web-client.agel" -- "$@" > /dev/null
}
json_num() { tr -d " \n" < "$1" | sed -n "s/.*\"$2\":\([0-9]*\).*/\1/p" | head -1; }

# backups name pid home kind url: three in a row, then the summary line's middle
backups() {
  name=$1 pid=$2 bhome=$3 kind=$4 url=$5
  walls=""
  for i in 1 2 3; do
    t0=$(ms)
    if [ "$kind" = ref ]; then
      curl -s --max-time 120 -H 'Content-Type: application/json' -H 'Sec-Fetch-Site: same-origin' -H "Origin: $url" -d '{}' "$url/api/extensions/cloud/actions/backup" > "$work/$name-backup.json"
      grep -q '"id"' "$work/$name-backup.json" || { echo "$name: backup failed: $(cat "$work/$name-backup.json")" >&2; exit 1; }
    else
      before=$(grep -c 'cloud-backup done' "$bhome/journal.agel" || true)
      curl -s -o /dev/null -H 'Content-Type: application/json' -d '{}' "$url/api/cloud-backup"
      n=0; until [ "$(grep -c 'cloud-backup done' "$bhome/journal.agel" || true)" -gt "$before" ]; do
        n=$((n + 1)); [ $n -lt 12000 ] || { echo "$name: backup timed out" >&2; exit 1; }
        grep -q "cloud-backup failed" "$bhome/journal.agel" && { echo "$name: backup failed" >&2; grep 'cloud-backup failed' "$bhome/journal.agel" >&2; exit 1; }
        sleep 0.01
      done
    fi
    walls="$walls$( [ -n "$walls" ] && echo , )$(( $(ms) - t0 ))"
  done
  bytes=$(json_num "$bhome/cloud-backup.json" bytes); uploaded=$(json_num "$bhome/cloud-backup.json" uploaded)
  printf '"backupMs":[%s],"bytes":%s,"uploaded":%s' "$walls" "${bytes:-0}" "${uploaded:-0}"
}

agel() { # name host
  name=$1 host=$2
  d="$work/$name"; project "$d/project" "$name"; mkdir -p "$d/user"
  printf '{"openai": {"baseUrl": "%s"}, "cloud": {"url": "%s", "machine": "%s"}}\n' "$endpoint" "$worker" "$name" > "$d/user/settings.json"
  ULTIMATE_CLOUD_TOKEN=$token ULTIMATE_CLOUD_SNAPSHOT_KEY=$key AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --provider openai --project "$d/project" \
    --home "$d/home" --user-dir "$d/user" > "$d/server.out" 2>&1 &
  pid=$!; pids="$pids $pid"
  until grep -q '^Ultimate: ' "$d/server.out" 2>/dev/null; do sleep 0.005; done
  url=$(sed -n 's/^Ultimate: //p' "$d/server.out")
  curl -s "${endpoint%/v1}/control/text" > /dev/null
  client "$url" agel "$turns"
  mid=$(backups "$name" "$pid" "$d/home" agel "$url")
  stop "$pid"
  t0=$(ms)
  ULTIMATE_CLOUD_TOKEN=$token ULTIMATE_CLOUD_SNAPSHOT_KEY=$key AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$d/project" --user-dir "$d/user" --home "$d/home" --dry-run > "$d/dry.out" 2>&1 || { cat "$d/dry.out" >&2; exit 1; }
  dry=$(( $(ms) - t0 )); t0=$(ms)
  ULTIMATE_CLOUD_TOKEN=$token ULTIMATE_CLOUD_SNAPSHOT_KEY=$key AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$d/project" --user-dir "$d/user" --home "$d/fresh" > "$d/restore.out" 2>&1 || { cat "$d/restore.out" >&2; exit 1; }
  full=$(( $(ms) - t0 ))
  cross=""
  if [ -n "${REF:-}" ]; then
    # the original's own restore takes the Agel backup: its database must hold Agel's turns
    r="$d/original"; mkdir -p "$r/pi" "$r/home/user/.ultimate"
    printf '{"onboarding": false, "cloud": {"url": "%s", "machine": "original"}}\n' "$worker" > "$r/home/user/.ultimate/settings.json"
    t0=$(ms)
    # shellcheck disable=SC2086
    (cd "$REF" && env $(env | grep -oE '^(ANTHROPIC|CLAUDE|ULTIMATE)[A-Z_]*' | sed 's/^/-u /') PI_CODING_AGENT_DIR="$r/pi" ULTIMATE_USER_HOME="$r/home/user" \
      ULTIMATE_CLOUD_TOKEN=$token ULTIMATE_CLOUD_SNAPSHOT_KEY=$key ULTIMATE_CLOUD_URL="$worker" ULTIMATE_HOME="$r/home" \
      node scripts/restore.ts --dir "$d/project" --yes) > "$d/original-restore.out" 2>&1 || { cat "$d/original-restore.out" >&2; exit 1; }
    took=$(( $(ms) - t0 ))
    users=$(sqlite3 "$r/home/state.sqlite" "select count(*) from entries where json_extract(record, '\$.kind') = 'pi.user'")
    [ "$users" -ge "$turns" ] || { echo "$name: the original restored $users user turns of $turns" >&2; exit 1; }
    cross=",\"originalRestoreMs\":$took,\"originalRestoredTurns\":$users"
  fi
  echo "{\"server\":\"$name\",$mid,\"restoreDryRunMs\":$dry,\"restoreMs\":$full$cross}"
}

reference() {
  major=$(node -p 'process.versions.node.split(".")[0]')
  [ "$major" -ge 24 ] || { echo "the reference needs node 24+ (found $(node -v))" >&2; return 1; }
  d="$work/ref"; project "$d/project" ref; mkdir -p "$d/pi" "$d/home/user/.ultimate"
  printf '{"providers": {"scripted": {"baseUrl": "%s", "api": "openai-completions", "apiKey": "scripted", "models": [{"id": "scripted-1"}]}}}\n' "$endpoint" > "$d/pi/models.json"
  echo '{"defaultProvider": "scripted", "defaultModel": "scripted-1"}' > "$d/pi/settings.json"
  printf '{"onboarding": false, "extensions": {"enable": ["cloud"]}, "cloud": {"url": "%s", "machine": "ref"}}\n' "$worker" > "$d/home/user/.ultimate/settings.json"
  port=${REF_PORT:-4798}
  refenv="PI_CODING_AGENT_DIR=$d/pi ULTIMATE_USER_HOME=$d/home/user ULTIMATE_MODEL=scripted/scripted-1 ULTIMATE_CLOUD_TOKEN=$token ULTIMATE_CLOUD_SNAPSHOT_KEY=$key"
  # shellcheck disable=SC2086
  (cd "$d/project" && env $(env | grep -oE '^(ANTHROPIC|CLAUDE|ULTIMATE)[A-Z_]*' | sed 's/^/-u /') $refenv ULTIMATE_HOME="$d/home" \
    node "$REF/bin/ultimate.ts" "$d/project" --port "$port" --no-open > "$d/server.out" 2>&1) &
  pid=$!; pids="$pids $pid"
  url="http://127.0.0.1:$port"
  n=0; until [ "$(curl -s -o /dev/null -w '%{http_code}' "$url/")" = 200 ]; do n=$((n + 1)); [ $n -lt 6000 ] || { tail -20 "$d/server.out" >&2; return 1; }; sleep 0.005; done
  curl -s "${endpoint%/v1}/control/text" > /dev/null
  client "$url" ref "$turns"
  mid=$(backups ref "$pid" "$d/home" ref "$url")
  stop $(tree "$pid")
  sleep 1
  t0=$(ms)
  # shellcheck disable=SC2086
  (cd "$REF" && env $refenv ULTIMATE_CLOUD_URL="$worker" ULTIMATE_HOME="$d/home" node scripts/restore.ts --dir "$d/project" --dry-run) > "$d/dry.out" 2>&1 || { cat "$d/dry.out" >&2; return 1; }
  dry=$(( $(ms) - t0 )); t0=$(ms)
  # shellcheck disable=SC2086
  (cd "$REF" && env $refenv ULTIMATE_CLOUD_URL="$worker" ULTIMATE_HOME="$d/fresh" node scripts/restore.ts --dir "$d/project" --yes) > "$d/restore.out" 2>&1 || { cat "$d/restore.out" >&2; return 1; }
  full=$(( $(ms) - t0 ))
  # Ultimate in Agel restores the original's backup: its database, imported
  mkdir -p "$d/agel-user"
  printf '{"cloud": {"url": "%s", "machine": "agel"}}\n' "$worker" > "$d/agel-user/settings.json"
  t0=$(ms)
  ULTIMATE_CLOUD_TOKEN=$token ULTIMATE_CLOUD_SNAPSHOT_KEY=$key "$root/ultimate/ultimate" restore --project "$d/project" --user-dir "$d/agel-user" --home "$d/agel-home" > "$d/agel-restore.out" 2>&1 || { cat "$d/agel-restore.out" >&2; return 1; }
  took=$(( $(ms) - t0 ))
  users=$(grep -c ' entry-at [0-9]* 2 user ' "$d/agel-home/journal.agel" || true)
  [ "$users" -ge "$turns" ] || { echo "ref: Ultimate in Agel restored $users user turns of $turns" >&2; cat "$d/agel-restore.out" >&2; return 1; }
  echo "{\"server\":\"ref\",$mid,\"restoreDryRunMs\":$dry,\"restoreMs\":$full,\"agelRestoreMs\":$took,\"agelRestoredTurns\":$users}"
}

case "${ONLY:-agel-rust}" in agel-rust) agel agel-rust "$rust" ;; esac
case "${ONLY:-agel-nim}" in agel-nim) agel agel-nim "$root/seeds/nim/agel host" ;; esac
if [ -n "${REF:-}" ]; then reference; fi
