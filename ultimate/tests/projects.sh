#!/bin/sh
# The projects rail and picker over two instances here and one "machine"
# reached through settings remotes (a third instance with its own user
# directory), an offline machine, the shared pin, the order, an instance
# that goes away; project references, quotes and the # picker, in a real
# browser when one is installed.
#   sh ultimate/tests/projects.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/projects.sh
set -eu
name=projects
. "$(dirname "$0")/lib-servers.sh"
mkdir -p "$work/app-two" "$work/far" "$work/user-far" "$work/bin"
for d in app-two far; do (cd "$work/$d" && git init -q -b main && git commit -q --allow-empty -m init); done
git -C "$work/app-two" remote add origin git@github.com:acme/app-two.git
cat > "$work/bin/gh" <<'E'
#!/bin/sh
[ "$3" = acme/app-two ] && echo '{"nameWithOwner":"Acme/app-two","visibility":"PRIVATE"}'
E
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"
echo '(ultimate "Asking.\n```call\n(ask \"Ship it?\" (\"Yes\" \"No\"))\n```" "done")' > "$work/two.agel"
cat > "$work/one.agel" <<'E'
(ultimate
  "Look at project:app-two, project:gone, project:far@studio and project:x@attic."
  "Driving.\n```call\n(browser \"/\" (\"wait\" \"a.project-ref[href]\") (\"eval\" \"[...document.querySelectorAll('a.project-ref')].slice(0, 4).map((a) => a.dataset.refProject + '=' + (a.href ? a.href.replace(/[0-9]{4,5}/, 'N') : a.title)).join(' ')\") (\"eval\" \"(document.querySelector('[data-quote]').click(), document.querySelector('[data-quote]').dataset.copied.split('\\\\n')[0].replace(/@[^ ]+/, '@M'))\") (\"eval\" \"(() => { const t = document.getElementById('composer-text'), d = new DataTransfer(); d.setData('text/plain', document.querySelector('[data-quote]').dataset.copied); t.focus(); t.dispatchEvent(new ClipboardEvent('paste', {clipboardData: d, bubbles: true, cancelable: true})); return document.querySelectorAll('.quote-chip').length + ' chip, text [' + t.value + ']'; })()\") (\"eval\" \"(async () => { const t = document.getElementById('composer-text'); t.dataset.pick = '1'; t.value = 'see #ult'; t.setSelectionRange(8, 8); t.dispatchEvent(new Event('input', {bubbles: true})); for (let i = 0; i < 300 && !document.querySelector('.ref-picker .item'); i++) await new Promise((r) => setTimeout(r, 100)); const n = document.querySelector('.ref-picker .item').textContent; t.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true, cancelable: true})); return n.slice(0, 2) + ' -> [' + t.value + ']'; })()\"))\n```"
  "driven")
E
printf '{"ports":{"%s":{"port":4750,"owner":"1:x"}}}' "$work/far" > "$work/user-far/tailscale.json"

# the far machine, with its own user directory
: > "$work/far.out"
AGEL_HOST="$host" ULTIMATE_CLOUD_MACHINE=studio "$root/ultimate/ultimate" web --port 0 --no-open --project "$work/far" \
  --home "$work/far-home" --user-dir "$work/user-far" --provider scripted > "$work/far.out" 2>&1 &
pids="$pids $!"
wait_for '^Ultimate: http://127' "$work/far.out"
far=$(sed -n 's/^Ultimate: //p' "$work/far.out" | head -1)
printf '{"remotes": {"studio": {"far": "%s"}, "attic": {"x": "http://127.0.0.1:1"}}, "projects": {"order": ["project"]}, "cloud": {"machine": "desk"}}' "$far" > "$work/user/settings.json"

project="$work/app-two"
start_server two --script "$work/two.agel"
project=""
two=$url two_pid=$server_pid two_journal=$j
curl -s -o /dev/null -H 'Content-Type: application/json' -d '{"text": "go", "mode": "steer", "conversation": 2}' "$two/api/submit"
start_server one --script "$work/one.agel"
open_stream "$work/events"
rail() { page | tr '\n' ' ' | sed -n 's/.*<nav id="rail"/<nav id="rail"/p' | sed 's|</nav>.*|</nav>|'; }
list() { curl -s "$url/api/projects$1"; }
has() { list "$1" | grep -qF -- "$2"; }

# ---- the list: this machine's, then the others'
until_ok "the other instance's counts: $(list '')" has '' '"waiting":1'
until_ok "its repository" has '' '"repo":{"name":"Acme/app-two","url":"https://github.com/Acme/app-two","visibility":"private"}'
until_ok "the far machine's project at its tailnet address" has '' '"url":"https://127.0.0.1:4750"'
until_ok "the machine that does not answer" has '' '"machine":"attic","offline":true'
has '?local=1' '"machine":"studio"' && fail "local=1 lists other machines"
has '?local=1' '"root"' && fail "local=1 tells folders"
r=$(rail)
expect "$r" 'data-project="app-two" data-state="waiting"' "a project waiting for the user"
expect "$r" 'data-project="project" data-state=' "this project"
expect "$r" 'Acme/app-two 🔒' "a private repository"
expect "$r" '1 for you' "the footer"
expect "$r" '<div class="rail-machine offline"><span>attic' "the offline machine's label"
printf '%s' "$r" | grep -o 'data-project="[a-z-]*"' | tr '\n' ' ' | grep -q '^data-project="project" data-project="app-two" data-project="far" data-project="x"' || fail "order: $(printf '%s' "$r" | grep -o 'data-project="[a-z-]*"')"
post /api/dialog '{"name": "projects"}'
wait_for 'id="project-filter"' "$work/events"
wait_for '<div class="group">studio</div>' "$work/events"

# ---- the pin is one for every instance
post /api/rail-pin '{}'
grep -q '"pinned":true' "$work/user/projects-rail.json" || fail "the pin was not kept"
expect "$(curl -s "$two/")" 'id="rail" aria-label="Projects" data-pinned' "the other instance's rail is pinned too"

# ---- references and quotes in a message
post /api/submit '{"text": "> Quoted from project:app-two@desk · conversation #2 · message #3 · agent\n> Ship it?\n\nWhat about project:app-two?", "mode": "steer"}'
wait_for 'project:x@attic' "$j"
p=$(page)
expect "$p" 'data-quote-card' "the quote's card"
expect "$p" 'data-ref-project="app-two" data-ref-machine="desk" data-ref-conversation="2" data-ref-entry="3"' "the quote's source"
expect "$p" '<blockquote>Ship it?</blockquote>' "the quoted text"
expect "$p" 'What about <a class="project-ref" data-ref-project="app-two"' "a reference in the user's text"
expect "$p" 'data-ref-project="x" data-ref-machine="attic"' "a full stop is not the machine's"
chrome=""
for c in "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" /usr/bin/google-chrome /usr/bin/chromium; do [ -x "$c" ] && chrome=$c; done
if [ -n "$chrome" ]; then
  post /api/submit '{"text": "drive", "mode": "steer"}'
  n=0; until grep -q '"driven"' "$j"; do n=$((n + 1)); [ $n -lt 4000 ] || fail "the browser step"; sleep 0.05; done
  b=$(grep '"browser"' "$j")
  expect "$b" 'app-two=http://127.0.0.1:N/?conversation=2&entry=3' "a quoted message's link"
  expect "$b" '> Quoted from project:project@M · conversation #2 · message #' "the copied quote"
  expect "$b" '1 chip, text []' "a pasted quote is a chip"
  expect "$b" '#2 -> [see #2 ]' "the # picker"
else
  echo "projects: no Chrome; skipping the page"
fi

# ---- an instance that stops leaves the rail
kill "$two_pid"; wait "$two_pid" 2>/dev/null || true
until_ok "a dead instance is dropped" sh -c "! curl -s '$url/api/projects' | grep -q app-two"
grep 'extension hook\|extension render\|^job' "$work"/*.out && fail "an extension failed"
echo "projects: ok"
