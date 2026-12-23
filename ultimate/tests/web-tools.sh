#!/bin/sh
# search and fetch through the Parallel API, and classify in codemode,
# against local fakes (tests/web-tools/fake.py): the requests carry the
# options asked for, several pages come back at once with their failures,
# the API's refusals are worded, this machine's own addresses never leave
# it, and the page shows result cards. In a script, classify asks once per
# question even when the script is replayed after a tool call, stops at its
# limit, ends with a usage line, and a 402 pauses the key.
#
#   sh ultimate/tests/web-tools.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/web-tools.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-web-tools.XXXXXX")
pid="" fake=""
trap 'st=$?; { [ -z "$pid" ] || kill $pid; [ -z "$fake" ] || kill $fake; wait; } 2>/dev/null || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; exit $st' EXIT
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
unset PARALLEL_API_KEY TYPESAFE_API_KEY 2>/dev/null || true
fail() { tail -60 "$work/out.txt" 2>/dev/null || true; cat "$work/log" 2>/dev/null || true; echo "web-tools: FAIL: $*"; exit 1; }
mkdir -p "$work/project" "$work/user" "$HOME"; echo "the file" > "$work/project/a.txt"
python3 "$here/web-tools/fake.py" "$work/log" > "$work/port" 2>/dev/null &
fake=$!
n=0; until [ -s "$work/port" ]; do n=$((n+1)); [ $n -lt 600 ] || fail "no fake service"; sleep 0.05; done
base="http://127.0.0.1:$(cat "$work/port")"
export ULTIMATE_PARALLEL_TEST_URL="$base"
sed "s|BASE|$base|g; s|LIMIT|3|" "$here/web-tools/script.agel" > "$work/script.agel"
printf '{"typesafeBaseUrl": "%s", "extensions": {"enable": ["classify"]}}' "$base" > "$work/user/settings.json"
port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
url="http://127.0.0.1:$port"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port "$port" --no-open --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --provider scripted --script "$work/script.agel" > "$work/out.txt" 2>&1 &
pid=$!
n=0; until curl -s -o /dev/null "$url/"; do n=$((n+1)); [ $n -lt 1200 ] || fail "server did not start"; sleep 0.1; done
j="$work/home/journal.agel"
post() { curl -s --max-time 60 -o /dev/null -H 'Content-Type: application/json' -d "$2" "$url$1"; }
turn() { post /api/submit '{"conversation": 2, "text": "Go."}'; n=0; until grep -q -- "assistant \"$1" "$j"; do n=$((n+1)); [ $n -lt 1800 ] || fail "timed out waiting for '$1'"; sleep 0.1; done; }
key() { post /api/secret-set "{\"name\": \"$1\", \"value\": \"$2\"}"; }
said() { grep -q -- "$1" "$j" || fail "$2: no '$1'"; }

# ---- 1. no key: search says so, one page is read by curl
turn 'Without a key'
said 'Missing PARALLEL_API_KEY: add it in the Secrets panel' "search without a key"
said '\[200 .*{\\"plain\\": \\"yes\\"}' "a page without a key"
said 'Fetching several pages at once needs the PARALLEL_API_KEY secret' "several pages without a key"
[ ! -s "$work/log" ] || fail "a request was sent without a key"
curl -s "$url/?conversation=2" > "$work/page"
grep -q 'data-arg-tab="secrets">Add key<' "$work/page" || fail "the failed card has no Add key button"

# ---- 2. a key
key PARALLEL_API_KEY good
turn 'With a key'
python3 - "$work/log" <<'EOF' || fail "the requests"
import json, sys
s, e, *_ = [json.loads(l) for l in open(sys.argv[1])]
assert s["path"] == "/search" and e["path"] == "/extract", (s, e)
b = s["body"]
assert b["objective"] == "What is Agel?" and b["search_queries"] == ["agel language", "agel lisp"] and b["mode"] == "turbo", b
assert b["advanced_settings"] == {"max_results": 5, "source_policy": {"after_date": "2026-01-31"}}, b
assert e["body"]["urls"] == ["https://a.example/1", "https://a.example/2"] and e["body"]["objective"] == "the syntax", e
EOF
said 'Found 2 results for: What is Agel?\\n\\nWarnings:\\n- Partly stale.\\n\\n1. Agel. A language\\nURL: https://docs.example.com/a\\nPublished: 2026-05-01\\nFirst excerpt.' "the results"
said '2. Untitled page\\nURL: https://blog.example.org/b' "a result without a title"
said 'Fetch errors:\\n- https://a.example/2 — not_found (HTTP 404)\\n\\n## A page\\n\\nSource: https://a.example/1\\n\\nThe \*\*whole\*\* page.' "the pages"
said 'Parallel API rate limit exceeded. Wait and try again.' "a 429"
said 'it broke on \[redacted\] (reference: r2)' "another refusal, without the key"
said 'maxResults is 1 to 20' "a bad count"
said 'unknown option depth; the options are searchQueries, maxResults, afterDate' "an unknown option"
said 'fetch takes an http or https URL' "a bad address"
[ "$(grep -c extract "$work/log")" = 1 ] || fail "a local address was sent to the API"
curl -s "$url/?conversation=2" > "$work/page"
has() { grep -q -- "$1" "$work/page" || fail "$2 is not on the page"; }
has 'What is Agel? · docs.example.com, blog.example.org</span><span class="dur">2 results · 1 warning<' "the search card's line"
has '<a href="https://docs.example.com/a" target="_blank" rel="noopener noreferrer">Agel. A language</a>' "a result's link"
has '<span class="dur">1 page · 1 failed<' "the fetch card's line"
key PARALLEL_API_KEY wrong
turn 'With a bad key'
said 'PARALLEL_API_KEY was rejected (HTTP 401)' "a rejected key"
grep -q 'bad key wrong' "$j" && fail "a key reached the journal"

# ---- 3. classify in a script
key TYPESAFE_API_KEY ts-good
turn 'Classified'
said 'the file\\n\\n\[classify: 2 calls · 2000 input tokens · ~\$0.000084\]' "the usage line"
said '\[classify: 3 calls · 3000 input tokens' "the second script's usage line"
[ "$(grep -c '"t": 1' "$work/log")" = 1 ] || fail "a replay asked again"
key TYPESAFE_API_KEY ts-poor
turn 'Paused'
[ "$(grep -c '"t": 4' "$work/log")" = 1 ] || fail "the 402 was not reached"
grep -q '"t": 5' "$work/log" && fail "a paused key was used"
said 'TypeSafe answered 402 (out of credits); calls with this key are paused' "the pause"
[ -z "$(ls "$work/home/classify" 2>/dev/null)" ] || fail "a script's log was left behind"
echo "web-tools: ok"
