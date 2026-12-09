#!/bin/sh
# Model providers beyond the subscriptions, against the fake model service
# (bench/model-endpoint.agel):
#   - Amazon Bedrock and Google Vertex AI (extensions/clouds.agel): each
#     credential kind (a Bedrock API key, AWS keys signed with SigV4 and a
#     session token, a Vertex API key) reaches the service;
#   - Pi's API-key providers (extensions/providers.agel), one per API:
#     Groq (chat completions), MiniMax (Anthropic messages), OpenAI
#     (responses), Gemini, Azure (api-key, deployment map), Cloudflare
#     Workers AI and AI Gateway (account and gateway in the URL, from the
#     environment and from auth.json); a key from the environment and one saved in
#     Pi's auth.json.
# The reply lands and usage is recorded; bad credentials surface the
# service's own error.
#
#   sh ultimate/tests/providers.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/providers.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-providers.XXXXXX")
pid=
trap 'st=$?; [ -z "$pid" ] || { kill $pid; wait $pid; } 2>/dev/null || true; [ -n "${KEEP:-}" ] || rm -rf "$work"; exit $st' EXIT
export ULTIMATE_TODAY=2026-01-01 HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
unset AWS_BEARER_TOKEN_BEDROCK AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE GOOGLE_CLOUD_API_KEY GOOGLE_CLOUD_PROJECT GCLOUD_PROJECT 2>/dev/null || true
mkdir -p "$work/project" "$work/user" "$HOME"
$host "$root/ultimate/prelude.agel" "$root/ultimate/json.agel" "$root/ultimate/http.agel" "$root/bench/model-endpoint.agel" -- 0 text > "$work/endpoint.out" 2>&1 &
pid=$!
n=0; until grep -q '^endpoint: ' "$work/endpoint.out"; do n=$((n+1)); [ $n -lt 200 ] || { cat "$work/endpoint.out"; echo "providers: FAIL (no endpoint)"; exit 1; }; sleep 0.05; done
base=$(sed -n 's|^endpoint: \(http://[^/]*\)/v1|\1|p' "$work/endpoint.out")
printf '{"bedrockBaseUrl": "%s", "vertexBaseUrl": "%s", "providerBaseUrls": {"groq": "%s/v1", "minimax": "%s", "openai-api": "%s/v1", "google": "%s/v1beta", "cloudflare-workers-ai": "%s/client/v4/accounts/{CLOUDFLARE_ACCOUNT_ID}/ai/v1", "cloudflare-ai-gateway": "%s/v1/{CLOUDFLARE_ACCOUNT_ID}/{CLOUDFLARE_GATEWAY_ID}/anthropic"}}' "$base" "$base" "$base" "$base" "$base" "$base" "$base" "$base" > "$work/user/settings.json"
fail() { cat "$work/out.txt"; echo "providers: FAIL ($1)"; exit 1; }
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
ask groq groq/openai/gpt-oss-120b GROQ_API_KEY=groq-test
grep -q 'Done\.' "$work/groq/journal.agel" || fail "Groq (chat completions)"
grep -q ' usage [0-9]* [0-9][0-9]* [0-9] ' "$work/groq/journal.agel" || fail "Groq usage ($(grep usage "$work/groq/journal.agel"))"
mkdir -p "$PI_CODING_AGENT_DIR"; printf '{"minimax": {"type": "api_key", "key": "mm-test"}}' > "$PI_CODING_AGENT_DIR/auth.json"
ask minimax minimax/MiniMax-M2.5
grep -q 'Done\.' "$work/minimax/journal.agel" || fail "MiniMax (Anthropic messages, key from auth.json)"
ask openai openai-api/gpt-6.1-sol OPENAI_API_KEY=openai-test
grep -q 'Done\.' "$work/openai/journal.agel" || fail "OpenAI (responses)"
grep -q ' usage [0-9]* 20 2 100 0 ' "$work/openai/journal.agel" || fail "OpenAI usage ($(grep usage "$work/openai/journal.agel"))"
ask badopenai openai-api/gpt-6.1-sol OPENAI_API_KEY=wrong
grep -q 'OpenAI answered 401: Incorrect API key provided' "$work/badopenai/journal.agel" "$work/out.txt" || fail "no OpenAI error"
ask gemini google/gemini-3.5-flash GEMINI_API_KEY=vertex-test
grep -q 'Done\.' "$work/gemini/journal.agel" || fail "Gemini"
ask azure azure/gpt-5.4 AZURE_OPENAI_API_KEY=azure-test AZURE_OPENAI_BASE_URL="$base/openai/v1/" AZURE_OPENAI_DEPLOYMENT_NAME_MAP="gpt-4.1=other, gpt-5.4=gpt-deploy"
grep -q 'Done\.' "$work/azure/journal.agel" || fail "Azure (responses, api-key, deployment name)"
ask azurenourl azure/gpt-5.4 AZURE_OPENAI_API_KEY=azure-test
grep -q 'Azure needs AZURE_OPENAI_BASE_URL' "$work/azurenourl/journal.agel" "$work/out.txt" || fail "no Azure endpoint message"
ask workers cloudflare-workers-ai/@cf/moonshotai/kimi-k2.6 CLOUDFLARE_API_KEY=cf-test CLOUDFLARE_ACCOUNT_ID=acct-test
grep -q 'Done\.' "$work/workers/journal.agel" || fail "Cloudflare Workers AI (account in the URL)"
printf '{"cloudflare-ai-gateway": {"type": "api_key", "key": "cf-test", "env": {"CLOUDFLARE_ACCOUNT_ID": "acct-test", "CLOUDFLARE_GATEWAY_ID": "gw-test"}}}' > "$PI_CODING_AGENT_DIR/auth.json"
ask gateway cloudflare-ai-gateway/claude-haiku-4-5
grep -q 'Done\.' "$work/gateway/journal.agel" || fail "Cloudflare AI Gateway (Anthropic, account and gateway from auth.json)"
ask badcf cloudflare-workers-ai/@cf/moonshotai/kimi-k2.6 CLOUDFLARE_API_KEY=wrong CLOUDFLARE_ACCOUNT_ID=acct-test
grep -q 'Cloudflare Workers AI answered 401: Authentication error' "$work/badcf/journal.agel" "$work/out.txt" || fail "no Cloudflare error"
ask nokey xai/grok-4.6
grep -q 'No xAI key: add XAI_API_KEY' "$work/nokey/journal.agel" "$work/out.txt" || fail "no missing-key message"
echo "providers: ok (Bedrock key, SigV4, Vertex key; Groq, MiniMax from auth.json, OpenAI, Gemini, Azure, Cloudflare Workers AI and AI Gateway; errors)"
