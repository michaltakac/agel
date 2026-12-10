#!/bin/sh
# Ultimate in Agel (Rust host, Nim host) against the TypeScript Ultimate,
# each started fresh with its web server, all talking to the same scripted
# OpenAI-compatible endpoint (bench/model-endpoint.agel):
#
#   boot        spawn until GET / answers 200
#   rss         resident memory of the server's process tree, idle and after the turns
#   page        bytes of the page and the assets it names; GET / latency
#   turns       20 one-reply turns and 20 turns with one shell call, timed
#               from the send to the answer (bench/web-client.agel)
#   model       model calls and the bytes of their requests (the prompt)
#   cpu         CPU time of the server's process tree for the whole run
#   disk        the state directory after the run
#
#   sh bench/ultimate-web.sh                     # Agel hosts only
#   REF=~/src/ultimate sh bench/ultimate-web.sh  # and the TypeScript Ultimate (needs node 24+, pnpm install done)
# Prints one JSON object per line.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
turns=${TURNS:-20}
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-web-bench.XXXXXX")
pids=""
stop() { for p in "$@"; do kill "$p" 2>/dev/null || true; done; for p in "$@"; do wait "$p" 2>/dev/null || true; done; }
cleanup() { stop $pids; sleep 0.5; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
rust="$root/target/release/agel-host"
lib="$root/ultimate/prelude.agel $root/ultimate/json.agel $root/ultimate/http.agel"

# The endpoint
# shellcheck disable=SC2086
$rust $lib "$root/bench/model-endpoint.agel" -- 0 text > "$work/endpoint.out" 2>&1 &
pids="$pids $!"
until grep -q '^endpoint:' "$work/endpoint.out" 2>/dev/null; do sleep 0.05; done
endpoint=$(sed -n 's/^endpoint: //p' "$work/endpoint.out")
mode() { curl -s "${endpoint%/v1}/control/$1" > /dev/null; }
stats() { curl -s "${endpoint%/v1}/control/stats"; }

ms() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }
tree() { # a pid and all its descendants
  echo "$1"; for c in $(pgrep -P "$1" 2>/dev/null); do tree "$c"; done
}
tree_rss() { # KiB
  tree "$1" | xargs ps -o rss= -p 2>/dev/null | awk '{ s += $1 } END { print s + 0 }'
}
# macOS's physical footprint (what Activity Monitor shows: resident plus
# compressed pages), summed over the tree; RSS drops when idle pages are
# compressed, so it is not steady across runs. 0 where footprint is missing.
tree_footprint() { # KiB
  command -v footprint >/dev/null 2>&1 || { echo 0; return; }
  f=$(mktemp "${TMPDIR:-/tmp}/footprint.XXXXXX")
  footprint -j "$f" $(tree "$1") >/dev/null 2>&1 || true
  python3 -c 'import json,sys
try: d=json.load(open(sys.argv[1])); print(sum(p.get("footprint",0) for p in d.get("processes",[]))//1024)
except Exception: print(0)' "$f"
  rm -f "$f"
}
tree_cpu() { # ms of user+system CPU, summed over the live tree
  tree "$1" | xargs ps -o time= -p 2>/dev/null | awk -F'[:.]' '{ s += ($1 * 60 + $2) * 1000 + $3 * 10 } END { print s + 0 }'
}
project() {
  mkdir -p "$1"
  (cd "$1" && git init -q -b main && printf 'print("hi")\n' > main.py && git add -A &&
    git -c user.name=Bench -c user.email=bench@example.invalid commit -qm init)
}
client() {
  # shellcheck disable=SC2086
  $rust $lib "$root/bench/client-shim.agel" "$root/ultimate/openai.agel" "$root/bench/web-client.agel" -- "$@"
}

measure() { # name url pid kind state-dir boot-ms
  name=$1 url=$2 pid=$3 kind=$4 state=$5 boot=$6
  sleep 1
  idle=$(tree_rss "$pid"); idlefp=$(tree_footprint "$pid")
  stats > /dev/null
  mode text; text=$(client "$url" "$kind" "$turns"); textModel=$(stats)
  mode bash; bash=$(client "$url" "$kind" "$turns" | sed 's/.*"turns"/{"turns"/'); bashModel=$(stats)
  echo "{\"server\":\"$name\",\"bootMs\":$boot,\"idleRssKiB\":$idle,\"rssAfterKiB\":$(tree_rss "$pid"),\"idleFootprintKiB\":$idlefp,\"footprintAfterKiB\":$(tree_footprint "$pid"),\"cpuMs\":$(tree_cpu "$pid"),\"stateKiB\":$(du -sk "$state" | cut -f1),\"text\":$text,\"textModel\":$textModel,\"bash\":$bash,\"bashModel\":$bashModel}"
}

agel() { # name host
  name=$1 host=$2
  d="$work/$name"; project "$d/project"; mkdir -p "$d/user"
  # no catalogue refresh from pi.dev: the bench measures the harness, not the network
  printf '{"openai": {"baseUrl": "%s"}, "piCatalogUrl": "off"}\n' "$endpoint" > "$d/user/settings.json"
  t0=$(ms)
  AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --provider openai --project "$d/project" \
    --home "$d/home" --user-dir "$d/user" > "$d/server.out" 2>&1 &
  pid=$!; pids="$pids $pid"
  until grep -q '^Ultimate: ' "$d/server.out" 2>/dev/null; do sleep 0.005; done
  url=$(sed -n 's/^Ultimate: //p' "$d/server.out")
  until [ "$(curl -s -o /dev/null -w '%{http_code}' "$url/")" = 200 ]; do sleep 0.005; done
  boot=$(( $(ms) - t0 ))
  measure "$name" "$url" "$pid" agel "$d/home" "$boot"
  stop "$pid"
}

reference() {
  major=$(node -p 'process.versions.node.split(".")[0]')
  [ "$major" -ge 24 ] || { echo "the reference needs node 24+ (found $(node -v))" >&2; return 1; }
  d="$work/ref"; project "$d/project"; mkdir -p "$d/pi" "$d/home/user/.ultimate"
  printf '{"providers": {"scripted": {"baseUrl": "%s", "api": "openai-completions", "apiKey": "scripted", "models": [{"id": "scripted-1"}]}}}\n' "$endpoint" > "$d/pi/models.json"
  echo '{"defaultProvider": "scripted", "defaultModel": "scripted-1"}' > "$d/pi/settings.json"
  echo '{"onboarding": false}' > "$d/home/user/.ultimate/settings.json"   # user settings: <user home>/.ultimate/settings.json
  port=${REF_PORT:-4797}
  t0=$(ms)
  (cd "$d/project" && env $(env | grep -oE '^(ANTHROPIC|CLAUDE|ULTIMATE)[A-Z_]*' | sed 's/^/-u /') \
    PI_CODING_AGENT_DIR="$d/pi" ULTIMATE_HOME="$d/home" ULTIMATE_USER_HOME="$d/home/user" ULTIMATE_MODEL=scripted/scripted-1 \
    node "$REF/bin/ultimate.ts" "$d/project" --port "$port" --no-open > "$d/server.out" 2>&1) &
  pid=$!; pids="$pids $pid"
  url="http://127.0.0.1:$port"
  n=0
  until [ "$(curl -s -o /dev/null -w '%{http_code}' "$url/")" = 200 ]; do
    n=$((n + 1)); [ $n -lt 6000 ] || { echo "reference did not start:" >&2; tail -20 "$d/server.out" >&2; stop $(tree "$pid"); return 1; }
    sleep 0.005
  done
  boot=$(( $(ms) - t0 ))
  measure ref "$url" "$pid" ref "$d/home" "$boot"
  stop $(tree "$pid")
}

# ONLY=ref (or agel-rust, agel-nim) runs one server.
case "${ONLY:-agel-rust}" in agel-rust) agel agel-rust "$rust" ;; esac
case "${ONLY:-agel-nim}" in agel-nim) agel agel-nim "$root/seeds/nim/agel host" ;; esac
if [ -n "${REF:-}" ]; then reference; fi
