#!/bin/sh
# Instance previews: a temporary home with its own settings and Pi folder,
# its own branch, pushes and foreign refs refused, the switcher and preview
# links in a real browser (when one is installed), stop removing the home,
# worktrees and branches, previews.json, a kept home, and the sweep of what
# a killed server left.
#   sh ultimate/tests/instance.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/instance.sh
set -eu
name=instance
. "$(dirname "$0")/lib-servers.sh"
export TMPDIR="$work/tmp" ULTIMATE_PREVIEW_START_MS=240000
mkdir -p "$TMPDIR" "$work/pi" "$work/one-home" "$work/kept"
echo '{"key": "k"}' > "$work/pi/auth.json"
echo '{"providers": {}}' > "$work/pi/models.json"
echo '{"instance": {"model": "scripted/preview-model"}}' > "$work/user/settings.json"
echo '[{"url": "http://127.0.0.1:59991", "conversation": 2}]' > "$work/one-home/previews.json"
git init -q --bare "$work/remote.git"
git -C "$work/project" remote add origin "$work/remote.git"
sed "s|@KEEP@|$work/kept|" "$here/instance/script.agel" > "$work/script.agel"
# the browser step needs one; without it the reply count stays the same
chrome=""
for c in "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" /usr/bin/google-chrome /usr/bin/chromium; do [ -x "$c" ] && chrome=$c; done

start_server one --script "$work/script.agel"
open_stream "$work/events"
post /api/submit '{"text": "one", "mode": "steer"}'
wait_for 'one-done' "$j"
grep -q 'Preview running at http' "$j" || fail "start: $(grep instance "$j" | cut -c1-600)"
home=$(ls -d "$TMPDIR"/ultimate-agel-instance-*)
purl=$(grep -o 'Preview running at http://[0-9.:]*' "$j" | head -1 | sed 's/.* //')
curl -s -f -o /dev/null "$purl/" || fail "the preview does not serve"

# ---- its own settings, Pi folder, model and branch
grep -q 'preview-model' "$home/user/settings.json" || fail "the preview has no copy of the settings"
[ -L "$home/pi/auth.json" ] || fail "the login is not a link"
[ -f "$home/pi/models.json" ] && [ ! -L "$home/pi/models.json" ] || fail "models.json is not a copy"
expect "$(curl -s "$purl/api/status")" 'preview-model' "instance.model"
prefix=$(cat "$home/prefix")
git -C "$work/project" show-ref -q --verify "refs/heads/${prefix}preview" || fail "no preview branch"
env_of=$(ps eww -o command= -p "$(cat "$home/preview.pid")" 2>/dev/null; tr '\0' '\n' < "/proc/$(cat "$home/preview.pid")/environ" 2>/dev/null || true)
expect "$env_of" "ULTIMATE_PREVIEW_BRANCH=${prefix}preview" "the preview's environment"
expect "$env_of" "$home/preview.gitconfig" "the preview's git configuration"
common=$(cd "$work/project/.git" && pwd -P)
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="includeIf.gitdir:$common.path" GIT_CONFIG_VALUE_0="$home/preview.gitconfig"
export GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
git -C "$work/project" push origin main > "$work/push.txt" 2>&1 && fail "a preview could push"
grep -q 'ultimate-preview-never-pushes' "$work/push.txt" || fail "push: $(cat "$work/push.txt")"
git -C "$work/project" branch stray > "$work/ref.txt" 2>&1 && fail "a preview could make a branch"
grep -q 'A preview moves only its own branches' "$work/ref.txt" || fail "ref: $(cat "$work/ref.txt")"
git -C "$work/project" branch "${prefix}7" || fail "the preview's own branch was refused"
git -C "$work/project" worktree add -q -b "${prefix}8" "$home/worktrees/8" HEAD || fail "the preview's own worktree was refused"
git init -q "$work/other" && git -C "$work/other" commit -q --allow-empty -m x || fail "another repository is guarded too"
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0

# ---- the list, the switcher and links
l=$(curl -s "$url/api/previews")
expect "$l" "\"url\":\"$purl\",\"conversation\":2,\"running\":true" "the running preview"
expect "$l" '"url":"http://127.0.0.1:59991","conversation":2,"running":false' "a stopped one of an earlier run"
expect "$(page)" '1 preview</span>' "the switcher"
if [ -n "$chrome" ]; then
  post /api/submit '{"text": "two", "mode": "steer"}'
  n=0; until grep -q 'two-done' "$j"; do n=$((n + 1)); [ $n -lt 4000 ] || fail "the browser step"; sleep 0.05; done
  b=$(grep 'tool "[0-9.]*" "browser"' "$j") || fail "no browser call: $(tail -3 "$j")"
  expect "$b" 'Not running / 1' "a link to a stopped preview, and none on a dev server's"
  expect "$b" 'This project|#2' "the switcher's list"
  expect "$b" 'http://127.0.0.1:N ● #2 · :N' "the frame and the chip naming it"
  expect "$b" 'frame null' "another surface closes the frame"
else
  echo "instance: no Chrome; skipping the page"
  post /api/submit '{"text": "two", "mode": "steer"}'
  wait_for 'two-done' "$j"
fi

# ---- stop: the home, its worktrees and branches go; refusals
post /api/submit '{"text": "three", "mode": "steer"}'
wait_for 'three-done' "$j"
grep -q "Stopped $purl" "$j" || fail "stop: $(tail -5 "$j")"
[ ! -e "$home" ] || fail "the temporary home stayed"
[ -z "$(git -C "$work/project" for-each-ref "refs/heads/$prefix*")" ] || fail "its branches stayed"
git -C "$work/project" worktree list | grep -q "$home" && fail "its worktree is still registered"
git -C "$work/project" show-ref -q --verify refs/heads/main || fail "main is gone"
curl -s -o /dev/null --max-time 5 "$purl/" && fail "the preview still serves"
grep -q "\"$purl\"" "$work/one-home/previews.json" || fail "previews.json: $(cat "$work/one-home/previews.json")"
grep -q 'home must be an absolute path' "$j" || fail "a relative home was taken"
grep -q '#99 is not one of your subagents' "$j" || fail "a stranger's workspace was taken"

# ---- a given home stays
post /api/submit '{"text": "four", "mode": "steer"}'
wait_for 'four-done' "$j"
[ -f "$work/kept/journal.agel" ] || fail "the kept home has no journal"
[ -f "$work/kept/instance-preserve" ] || fail "the kept home is not marked"

# ---- a killed server's preview is stopped and its home swept at the next start
post /api/submit '{"text": "five", "mode": "steer"}'
wait_for 'five-done' "$j"
home=$(ls -d "$TMPDIR"/ultimate-agel-instance-*)
ppid=$(cat "$home/preview.pid") prefix=$(cat "$home/prefix")
mkdir -p "$TMPDIR/ultimate-agel-instance-foreign"
kill -9 "$server_pid"; wait "$server_pid" 2>/dev/null || true
kill -0 "$ppid" || fail "the preview did not outlive its killed owner"
start_server one --script "$work/script.agel"
until_ok "the sweep removes the dead home" test ! -e "$home"
kill -0 "$ppid" 2>/dev/null && fail "the orphaned preview still runs"
[ -d "$TMPDIR/ultimate-agel-instance-foreign" ] || fail "a home without a lease was removed"
[ -z "$(git -C "$work/project" for-each-ref "refs/heads/$prefix*")" ] || fail "the sweep left the preview's branch"
grep 'extension hook\|extension render\|^job' "$work/one.out" && fail "an extension failed"
echo "instance: ok"
