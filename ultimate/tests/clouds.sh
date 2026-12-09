#!/bin/sh
# Amazon Bedrock and Google Vertex AI against the fake model service
# (bench/model-endpoint.agel): each credential kind reaches the service
# (a Bedrock API key, AWS keys signed with SigV4 and a session token, a
# Vertex API key), the reply lands, and usage and cost are recorded; bad
# credentials surface the service's own error.
#
#   sh ultimate/tests/clouds.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/clouds.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-clouds.XXXXXX")
pid=
trap '[ -z "$pid" ] || { kill $pid; wait $pid; } 2>/dev/null; [ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
export ULTIMATE_TODAY=2026-01-01 HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
unset AWS_BEARER_TOKEN_BEDROCK AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE GOOGLE_CLOUD_API_KEY GOOGLE_CLOUD_PROJECT GCLOUD_PROJECT 2>/dev/null || true
mkdir -p "$work/project" "$work/user" "$HOME"
$host "$root/ultimate/prelude.agel" "$root/ultimate/json.agel" "$root/ultimate/http.agel" "$root/bench/model-endpoint.agel" -- 0 text > "$work/endpoint.out" 2>&1 &
pid=$!
n=0; until grep -q '^endpoint: ' "$work/endpoint.out"; do n=$((n+1)); [ $n -lt 200 ] || { cat "$work/endpoint.out"; echo "clouds: FAIL (no endpoint)"; exit 1; }; sleep 0.05; done
base=$(sed -n 's|^endpoint: \(http://[^/]*\)/v1|\1|p' "$work/endpoint.out")
printf '{"bedrockBaseUrl": "%s", "vertexBaseUrl": "%s"}' "$base" "$base" > "$work/user/settings.json"
fail() { cat "$work/out.txt"; echo "clouds: FAIL ($1)"; exit 1; }
# ask NAME MODEL [ENV...]: one turn on MODEL, in its own home
ask() {
  name=$1 model=$2; shift 2
  env "$@" AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/$name" --user-dir "$work/user" \
    --model "$model" --input "Hello." > "$work/out.txt" 2>&1 || true
}
ask bearer bedrock/anthropic.claude-haiku-4-5-20251001-v1:0 AWS_BEARER_TOKEN_BEDROCK=bedrock-test
grep -q 'Done\.' "$work/bearer/journal.agel" || fail "Bedrock API key"
grep -q ' usage [0-9]* 300 2 ' "$work/bearer/journal.agel" || fail "Bedrock usage ($(grep usage "$work/bearer/journal.agel"))"
ask sigv4 bedrock/global.anthropic.claude-opus-5-5 AWS_ACCESS_KEY_ID=AKIATEST AWS_SECRET_ACCESS_KEY=secret AWS_SESSION_TOKEN=session-test AWS_REGION=eu-west-1
grep -q 'Done\.' "$work/sigv4/journal.agel" || fail "SigV4"
ask badaws bedrock/anthropic.claude-sonnet-5-5 AWS_BEARER_TOKEN_BEDROCK=wrong
grep -q 'Bedrock answered 403: The security token included in the request is invalid' "$work/badaws/journal.agel" "$work/out.txt" || fail "no Bedrock error"
ask vertex vertex/gemini-3.5-flash GOOGLE_CLOUD_API_KEY=vertex-test
grep -q 'Done\.' "$work/vertex/journal.agel" || fail "Vertex API key"
grep -q ' usage [0-9]* 300 2 100 0 ' "$work/vertex/journal.agel" || fail "Vertex usage ($(grep usage "$work/vertex/journal.agel"))"
ask badgcp vertex/gemini-3.5-flash GOOGLE_CLOUD_API_KEY=wrong
grep -q 'Vertex AI answered 401: API keys are not supported' "$work/badgcp/journal.agel" "$work/out.txt" || fail "no Vertex error"
ask none bedrock/anthropic.claude-sonnet-5-5 PATH=/usr/bin:/bin
grep -q 'No AWS credentials for Bedrock' "$work/none/journal.agel" "$work/out.txt" || fail "no missing-credentials message"
echo "clouds: ok (Bedrock key, SigV4, Vertex key, errors)"
