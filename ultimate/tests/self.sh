#!/bin/sh
# Ultimate's awareness of its own core, as the original's self extension,
# on a project that holds the clone it runs on: "core changed · restart" in
# the status line; a restart that drains (the running command finishes,
# then the core swaps and the conversation goes on); Restart anyway; a
# rolled-back restart shown with its reason; and a landing that changed the
# core restarting by itself.
#   sh ultimate/tests/self.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/self.sh
set -eu
name=self
. "$(dirname "$0")/lib.sh"
clone="$work/project/ultimate"
mkdir -p "$clone/extensions"
for f in $(cat "$root/ultimate/manifest") manifest codemode-lib.agel supervisor.agel; do cp "$root/ultimate/$f" "$clone/$f"; done
cp -R "$root/ultimate/agents" "$root/ultimate/web" "$clone/"
git -C "$work/project" add -A && git -C "$work/project" commit -qm clone
export ULTIMATE_CLONE="$clone"
launcher=ultimate-supervised
swaps() { grep -c 'supervisor: swapped to core generation' "$work/server.out" || true; }
reopen() { # the server came back on a new port: $1 servers so far
  wait_count '^Ultimate: http' "$work/server.out" "$1"
  url=$(sed -n 's/^Ultimate: //p' "$work/server.out" | tail -1)
  open_page 'c=2'
}
start_web "$here/self/script.agel"
hasnt "$(get /)" 'data-core-changed' "nothing changed yet"

# ---- the core's source changes; Restart waits for the running command
echo '; a harmless change' >> "$clone/extensions/info.agel"
git -C "$work/project" commit -qam "Change info"
page_has / 'data-core-changed'
say_to 2 "Run something."
wait_for 'sleep 8' "$j"
post /api/restart '{}'
wait_for 'data-draining' "$work/events"
[ "$(swaps)" = 0 ] || fail "it did not wait for the command"
wait_for 'done-bash' "$j" 2400
reopen 2
wait_for '"After the restart."' "$j" 2400
[ "$(swaps)" = 1 ] || fail "no swap"
injournal 'done-bash.*\[exit 0\]" #f' "the command finished before the swap"
wait_for 'Restarted · gen 2 · .*info.agel' "$work/events"

# ---- Restart anyway, onto a core that fails its self-test
say_to 2 "Run for long."
wait_for 'sleep 200' "$j"
echo '(def self-test (fn () (begin (io/print "THIS CORE IS BROKEN") 1)))' >> "$clone/main.agel"
post /api/restart '{"force": "yes"}'
wait_for 'rolled back to the last good core' "$work/server.out" 2400
reopen 3
wait_for '"Going on."' "$j" 2400
page_has / 'data-restart-failed'
post /api/dialog '{"name": "restart-failed"}'
wait_for 'THIS CORE IS BROKEN' "$work/events"
grep -q 'THIS CORE' "$clone/main.agel" && fail "the source was not rolled back"

# ---- a landing that changes the core restarts by itself
say_to 2 "Change the core."
wait_for 'Restarts the host' "$j" 2400
wait_count 'supervisor: swapped to core generation' "$work/server.out" 2
reopen 4
wait_for '"It landed."' "$j" 2400
echo "self: ok"
