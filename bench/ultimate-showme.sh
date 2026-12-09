#!/bin/sh
# ShowMe end to end with a scripted model: Ultimate in Agel (Rust host, Nim
# host) and the TypeScript Ultimate each start a preview, ask about it,
# rewrite the brief, record a two-step route (press a control, expect
# another) and verify it by replaying it in headless Chromium:
#
#   preview     from the message to a running preview
#   recorder    from the question to the recorder's first turn (brief included)
#   verify      from the save to the passing replay (browser start, page
#               load, framing the preview, both steps)
#   total       from the message to the verified walkthrough
#
# The reference runs with its own scripted model (test/e2e/scripted-model.ts)
# and needs a branch to own the preview, so its run has one more turn.
#   sh bench/ultimate-showme.sh                     # Agel hosts only (needs Chrome)
#   REF=~/src/ultimate sh bench/ultimate-showme.sh  # and the TypeScript Ultimate (node 24+, pnpm install done)
# Prints one JSON object per line.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-showme-bench.XXXXXX")
pids=""
tree() { echo "$1"; for c in $(pgrep -P "$1" 2>/dev/null); do tree "$c"; done; }
cleanup() { all=""; for p in $pids; do all="$all $(tree "$p")"; done; for p in $all; do kill "$p" 2>/dev/null || true; done; sleep 0.5; [ -n "${KEEP:-}" ] || rm -rf "$work"; }
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir"; mkdir -p "$HOME"

# entry time (ms) of the first journal line matching a pattern
at() { grep -m1 -- "$1" "$2" | sed -n 's/^([0-9]* entry-at \([0-9]*\) .*/\1/p'; }

agel() { # name host
  name=$1 host=$2 d="$work/$name"
  mkdir -p "$d/project" "$d/user"
  (cd "$d/project" && git init -q -b main && echo hi > a.txt && git add -A && git -c user.name=b -c user.email=b@example.invalid commit -qm init)
  printf '{"extensions": {"enable": ["showme"]}}' > "$d/user/settings.json"
  AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "$d/project" --home "$d/home" --user-dir "$d/user" \
    --provider scripted --script "$root/bench/showme-script.agel" > "$d/server.out" 2>&1 &
  pids="$pids $!"
  until grep -q '^Ultimate: http' "$d/server.out" 2>/dev/null; do sleep 0.05; done
  url=$(sed -n 's/^Ultimate: //p' "$d/server.out" | head -1)
  j="$d/home/journal.agel"
  curl -s -o /dev/null -H 'Content-Type: application/json' -d '{"text": "Start a preview and ask me about it.", "mode": "steer"}' "$url/api/submit"
  n=0; until grep -q 'showme-verified\|showme-verify-failed' "$j" 2>/dev/null; do n=$((n + 1)); [ $n -lt 1800 ] || { echo "$name: no verification" >&2; tail -20 "$d/server.out" >&2; exit 1; }; sleep 0.1; done
  grep -q 'showme-verified' "$j" || { echo "$name: the replay failed: $(grep showme-verify "$j")" >&2; exit 1; }
  sleep 0.5
  t0=$(at ' user "Start a preview' "$j"); tp=$(at ' tool "[0-9.]*" "instance"' "$j"); ta=$(at '(ask \\"The Extensions' "$j")
  rec=$(grep -m1 ' conv [0-9]* [a-z]* "showme" ' "$j" | sed 's/^([0-9]* conv \([0-9]*\) .*/\1/')
  tr=$(grep -m1 "^([0-9]* entry-at [0-9]* $rec assistant" "$j" | sed -n 's/^([0-9]* entry-at \([0-9]*\) .*/\1/p')
  ts=$(at ' tool "[0-9.]*" "showme_save"' "$j"); tv=$(grep ' tool "[0-9.]*" "browser"' "$j" | tail -1 | sed -n 's/^([0-9]* entry-at \([0-9]*\) .*/\1/p')
  echo "{\"server\":\"$name\",\"previewMs\":$((tp - t0)),\"recorderMs\":$((tr - ta)),\"verifyMs\":$((tv - ts)),\"totalMs\":$((tv - t0))}"
}

reference() {
  port=${REF_PORT:-4799} REF="$REF" node --input-type=module - <<'EOF'
import { spawn, execSync } from 'node:child_process'
import { mkdtemp, mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
const REF = process.env.REF
const { scriptedModel } = await import(REF + '/test/e2e/scripted-model.ts')
const steps = [
  { say: 'Open the inbox.', do: { label: 'Show Inbox', action: 'press' }, expect: { label: 'Back to @ultimate' } },
  { say: 'Go back to the agent.', do: { label: 'Back to @ultimate', action: 'press' }, expect: { label: 'Model and thinking' } },
]
const at = {}
const mark = (k) => { at[k] ??= Date.now() }
const model = await scriptedModel(({ role, text }) => {
  if (role === 'user' && text.includes('BENCH-START')) return { tool: { name: 'branch', args: { prompt: 'BENCH-BRANCH: start a preview and ask about it.', title: 'Preview' } } }
  if (role === 'user' && text.includes('BENCH-BRANCH') && !text.includes('Does it read well')) return { tool: { name: 'instance', args: { action: 'start' } } }
  if (role === 'tool' && /http:\/\/127\.0\.0\.1:\d+/.test(text) && !text.includes('Verify it now') && !at.ask) {
    mark('preview'); mark('ask')
    return { tool: { name: 'ask', args: { text: 'The preview is up.', questions: [{ text: 'Does it read well?', kind: 'confirm' }] } } }
  }
  if (role === 'user' && text.includes('Does it read well')) return { text: JSON.stringify({ brief: 'Look at the preview page.', quotedInBrief: [], question: 'Is the page clear?' }) }
  if (role === 'user' && text.includes('Is the page clear')) { mark('recorder'); return { tool: { name: 'showme_save', args: { steps } } } }
  const verify = /exactly this browser call[^:]*: (\{.*\})\. If/s.exec(text)
  if (role === 'tool' && verify) { mark('save'); return { tool: { name: 'browser', args: JSON.parse(verify[1]) } } }
  if (role === 'tool' && text.includes('showme.verif')) { mark('verified'); at.ok = text.includes('showme.verified') && !text.includes('verify-failed'); return { text: 'Verified.' } }
  return { text: 'Done.' }
})
const d = await mkdtemp(join(tmpdir(), 'ref-showme-'))
const project = join(d, 'project'); await mkdir(project)
execSync('git init -q -b main && echo hi > a.txt && git add -A && git -c user.name=b -c user.email=b@example.invalid commit -qm init', { cwd: project })
await mkdir(join(d, 'user/.ultimate'), { recursive: true })
await writeFile(join(d, 'user/.ultimate/settings.json'), JSON.stringify({ onboarding: false, extensions: { enable: ['showme'] }, summaryModel: 'scripted/scripted-1' }))
const env = { ...process.env, ...model.env, ULTIMATE_HOME: join(d, 'home'), ULTIMATE_USER_HOME: join(d, 'user'), ULTIMATE_MODEL: 'scripted/scripted-1' }
for (const k of Object.keys(env)) if (/^(ANTHROPIC|CLAUDE|ULTIMATE_CLOUD)/.test(k)) delete env[k]
const child = spawn('node', [REF + '/bin/ultimate.ts', project, '--port', process.env.port, '--no-open'], { cwd: project, env, stdio: 'ignore', detached: true })
const url = 'http://127.0.0.1:' + process.env.port
const until = async (f, ms, what) => { const end = Date.now() + ms; while (Date.now() < end) { if (await f()) return; await new Promise((r) => setTimeout(r, 50)) } throw new Error('timed out: ' + what) }
try {
  await until(async () => (await fetch(url + '/').catch(() => ({ status: 0 }))).status === 200, 120000, 'boot')
  const hdr = { 'Content-Type': 'application/json', Origin: url, 'Sec-Fetch-Site': 'same-origin' }
  const standing = await (await fetch(url + '/api/extensions/subagents/actions/standing', { method: 'POST', headers: hdr, body: JSON.stringify({ args: { name: 'ultimate' } }) })).json()
  const t0 = Date.now()
  await fetch(url + '/api/conversations/' + standing.result + '/submit', { method: 'POST', headers: hdr, body: JSON.stringify({ text: 'BENCH-START' }) })
  await until(() => at.verified, 240000, 'verification')
  if (!at.ok) throw new Error('the replay failed')
  console.log(JSON.stringify({ server: 'ref', previewMs: at.preview - t0, recorderMs: at.recorder - at.ask, verifyMs: at.verified - at.save, totalMs: at.verified - t0 }))
} finally {
  try { process.kill(-child.pid, 'SIGTERM') } catch {}
  await model.close()
}
EOF
}

case "${ONLY:-agel-rust}" in agel-rust) agel agel-rust "$root/target/release/agel-host" ;; esac
case "${ONLY:-agel-nim}" in agel-nim) agel agel-nim "$root/seeds/nim/agel host" ;; esac
if [ -n "${REF:-}" ]; then reference; fi
