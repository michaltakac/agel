#!/bin/sh
# The update extension on a clone of a local repository made from this core:
# the stable and nightly channels, the state and popover, the summary, the
# refusals (local changes, another branch, a diverged clone, a migration
# guide), Upgrade with @ultimate, applying, the events, "updated · restart",
# the restart when idle, and an update of another machine's clone.
#   sh ultimate/tests/update.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/update.sh
set -eu
name=update
. "$(dirname "$0")/lib-servers.sh"
up="$work/upstream" clone="$work/clone"
mkdir -p "$up"
cp -R "$root/ultimate" "$up/ultimate"
rm -rf "$up/ultimate/tests"
mkdir -p "$up/ultimate/tests"
git -C "$up" init -q -b main
commit() { git -C "$up" add -A && git -C "$up" commit -qm "$1"; }
commit "first"
git -C "$up" tag v1.2.9
git clone -q "$up" "$clone"
first=$(git -C "$clone" rev-parse HEAD)
echo one > "$up/notes.txt"; commit "Start faster"
echo '; newer' >> "$up/ultimate/icons.agel"; commit "Keep the journal small"

# servers here run the clone's core, not this checkout's
core() { # server name, script name, extra args...
  sname=$1; run=$2; shift 2
  : > "$work/$sname.out"
  AGEL_HOST="$host" "$clone/ultimate/$run" web --port 0 --no-open --project "$work/project" \
    --home "$work/$sname-home" --user-dir "$work/user" --provider scripted --script "$here/update/script.agel" "$@" > "$work/$sname.out" 2>&1 &
  server_pid=$!
  pids="$pids $server_pid"
  wait_for '^Ultimate: http://127' "$work/$sname.out"
  url=$(sed -n 's/^Ultimate: //p' "$work/$sname.out" | head -1)
  j="$work/$sname-home/journal.agel"
}
state() { curl -s "$url/api/update-state"; }
says() { state | grep -qF -- "$1"; }
check() { until_ok "no check runs" says '"busy":null'; post /api/update-check '{}'; until_ok "$1 ($(state))" says "$1"; until_ok "the check ends" says '"busy":null'; }

export ULTIMATE_UPDATE_SETTLE_MS=500
core one ultimate
open_stream "$work/events"
until_ok "the first state" says '"head"'

# ---- stable: only a release counts; nightly follows the branch
check '"latest":"v1.2.9"'
says '"behind":0' || fail "stable took commits without a release: $(state)"
expect "$(page)" 'v1.2.9' "the version in the status line"
post /api/update-channel '{"channel": "nightly"}'
until_ok "nightly sees the commits" says '"behind":2'
grep -q '"channel": "nightly"' "$work/user/settings.json" || fail "the channel was not saved"
until_ok "the summary" grep -q 'Faster start' "$clone/.git/ultimate-agel-update-summary.json"
post /api/dialog '{"name": "update"}'
wait_for 'main is 2 commits behind' "$work/events"
wait_for '<li>Smaller journal</li>' "$work/events"
wait_for 'needs a restart of every Ultimate' "$work/events"
expect "$(page)" 'data-update="behind"' "the item while behind"
post /api/update-channel '{"channel": "stable"}'
until_ok "back on stable, nothing is behind" says '"behind":0'
git -C "$up" tag v1.10.0
git -C "$up" tag not-a-release
check '"targettag":"v1.10.0"'
expect "$(page)" '↓ v1.10.0' "the release in the status line"

# ---- refusals change nothing
echo local >> "$clone/ultimate/agents/scout.md"
check 'uncommitted changes to tracked files'
expect "$(page)" 'data-update="refused"' "the item when refused"
post /api/update '{}'
wait_for 'Update refused: The clone has uncommitted changes' "$work/events"
git -C "$clone" checkout -q -- ultimate/agents/scout.md
git -C "$clone" checkout -q -b side
check 'The clone is on side, not on main.'
git -C "$clone" checkout -q main
[ "$(git -C "$clone" rev-parse HEAD)" = "$first" ] || fail "a refused update moved the clone"
grep -q 'update-event refused' "$j" || fail "no update.refused event"

# ---- the agent's tool applies the release; the core is stale
check '"targettag":"v1.10.0"'
post /api/submit '{"text": "one", "mode": "steer"}'
wait_for 'one-done' "$j"
grep -q 'Updated 2 commits' "$j" || fail "apply: $(grep update "$j" | tail -3 | cut -c1-600)"
[ "$(git -C "$clone" rev-parse HEAD)" = "$(git -C "$up" rev-parse 'v1.10.0^{commit}')" ] || fail "the clone is not on the release"
[ "$(git -C "$clone" symbolic-ref --short HEAD)" = main ] || fail "the update detached HEAD"
grep -q 'update-event applied' "$j" || fail "no update.applied event"
until_ok "updated · restart" says '"restart":true'
expect "$(page)" 'data-update="restart"' "the item after an update"

# ---- a migration guide pauses Update now; @ultimate gets the guide
mkdir -p "$up/migrations"; echo '# Move the attic first' > "$up/migrations/1.11.0.md"; echo x > "$up/migrations/README.md"
commit "New layout"; git -C "$up" tag v1.11.0
check '"migrations":["migrations/1.11.0.md"]'
post /api/update '{}'
wait_for 'brings a migration guide' "$work/events"
post /api/update-upgrade '{}'
wait_for 'guide-read' "$j"
grep -q 'Move the attic first' "$j" || fail "the guide was not handed over"
n=$(grep -c 'Upgrade Ultimate: the clone' "$j")
post /api/update-upgrade '{}'
sleep 1
[ "$(grep -c 'Upgrade Ultimate: the clone' "$j")" = "$n" ] || fail "the same range was handed over twice"
post /api/submit '{"text": "go", "mode": "steer"}'
wait_for 'three-done' "$j"
[ "$(git -C "$clone" rev-parse HEAD)" = "$(git -C "$up" rev-parse HEAD)" ] || fail "allow-migration did not apply"

# ---- another machine's clone, through remotes: a plain update, never a migration
echo two > "$up/notes.txt"; commit "Small fix"; git -C "$up" tag v1.11.1
check '"targettag":"v1.11.1"'
remote=$url
printf '{"remotes": {"studio": {"app": "%s"}}}' "$remote" > "$work/user/settings.json"
core two ultimate
open_stream "$work/two.events"
post /api/dialog '{"name": "update"}'
wait_for 'data-update-machine="studio"' "$work/two.events"
wait_for 'data-arg-machine="studio">Update<' "$work/two.events"
post /api/update-remote '{"machine": "studio"}'
wait_for 'patch.*toast\|data: toast' "$work/two.events"
grep -q 'Updated studio' "$work/two.events" || fail "the other machine: $(grep -A1 'toast' "$work/two.events" | tail -2)"
[ "$(git -C "$clone" rev-parse HEAD)" = "$(git -C "$up" rev-parse HEAD)" ] || fail "the other machine's clone did not move"

# ---- a diverged clone is refused; the lock keeps a second updater out
echo mine > "$clone/mine.txt"; git -C "$clone" add -A; git -C "$clone" commit -qm mine
echo three > "$up/notes.txt"; commit "Another fix"; git -C "$up" tag v1.11.2
check 'main has diverged from origin'
post /api/update '{}'
wait_for 'Update refused: main has diverged' "$work/two.events"
git -C "$clone" reset -q --hard HEAD~1
mkdir "$clone/.git/ultimate-agel-update.lock"; echo $$ > "$clone/.git/ultimate-agel-update.lock/pid"
until_ok "no check runs" says '"busy":null'
post /api/update '{}'
wait_for 'Another Ultimate is updating this clone' "$work/two.events"
rm -rf "$clone/.git/ultimate-agel-update.lock"

# ---- opted in, an idle supervised instance restarts itself once on a changed core
echo '{"update": {"autoRestartWhenIdle": true}}' > "$work/user/settings.json"
core three ultimate-supervised
until_ok "supervised" says '"supervised":true'
echo '; changed' >> "$clone/ultimate/icons.agel"
post /api/update-check '{}'
wait_for 'swapped to core generation 2' "$work/three.out"
wait_for '"key"' "$work/three-home/update-auto-restart.json"
grep 'extension hook\|extension render\|^job' "$work"/*.out && fail "an extension failed"
echo "update: ok"
