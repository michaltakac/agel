#!/bin/sh
# Every Ultimate-in-Agel test on one host (AGEL_HOST, default the Rust host).
#   sh ultimate/tests/all.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/all.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
sh "$here/names.sh"
files=$(sed "s|^|$root/ultimate/|" "$root/ultimate/manifest")
# shellcheck disable=SC2086
$host $files "$here/check.agel" "$here/prelude-test.agel"
# shellcheck disable=SC2086
$host $files "$here/check.agel" "$here/core-test.agel"
$host "$root/ultimate/prelude.agel" "$here/check.agel" "$here/events-test.agel"
AGEL_HOST="$host" sh "$here/scenario.sh"
AGEL_HOST="$host" sh "$here/team.sh"
AGEL_HOST="$host" sh "$here/messages.sh"
AGEL_HOST="$host" sh "$here/isolate.sh"
AGEL_HOST="$host" sh "$here/summaries.sh"
AGEL_HOST="$host" sh "$here/providers.sh"
AGEL_HOST="$host" sh "$here/families.sh"
AGEL_HOST="$host" sh "$here/recovery.sh"
AGEL_HOST="$host" sh "$here/swap.sh"
AGEL_HOST="$host" sh "$here/host-swap.sh"
AGEL_HOST="$host" sh "$here/reflect.sh"
AGEL_HOST="$host" sh "$here/reload.sh"
AGEL_HOST="$host" sh "$here/confine.sh"
AGEL_HOST="$host" sh "$here/keep-warm.sh"
AGEL_HOST="$host" sh "$here/keep-warm-pause.sh"
AGEL_HOST="$host" sh "$here/pause.sh"
AGEL_HOST="$host" sh "$here/watchdog.sh"
AGEL_HOST="$host" sh "$here/automations.sh"
AGEL_HOST="$host" sh "$here/plan.sh"
AGEL_HOST="$host" sh "$here/codemode.sh"
AGEL_HOST="$host" sh "$here/goal.sh"
AGEL_HOST="$host" sh "$here/context.sh"
AGEL_HOST="$host" sh "$here/side-chat.sh"
AGEL_HOST="$host" sh "$here/rewind.sh"
AGEL_HOST="$host" sh "$here/tester.sh"
AGEL_HOST="$host" sh "$here/dictation.sh"
AGEL_HOST="$host" sh "$here/read-aloud.sh"
AGEL_HOST="$host" sh "$here/sounds.sh"
AGEL_HOST="$host" sh "$here/web.sh"
AGEL_HOST="$host" sh "$here/ext.sh"
AGEL_HOST="$host" sh "$here/cloud.sh"
AGEL_HOST="$host" sh "$root/bench/ultimate-durable.sh"
AGEL_HOST="$host" sh "$here/showme.sh"
AGEL_HOST="$host" sh "$here/dream.sh"
AGEL_HOST="$host" sh "$here/row-menu.sh"
AGEL_HOST="$host" sh "$here/health.sh"
AGEL_HOST="$host" sh "$here/catchup.sh"
AGEL_HOST="$host" sh "$here/secrets.sh"
AGEL_HOST="$host" sh "$here/activity.sh"
AGEL_HOST="$host" sh "$here/tailscale.sh"
AGEL_HOST="$host" sh "$here/presence.sh"
AGEL_HOST="$host" sh "$here/build-note.sh"
AGEL_HOST="$host" sh "$here/push-actions.sh"
AGEL_HOST="$host" sh "$here/getready.sh"
AGEL_HOST="$host" sh "$here/sidebar-agents.sh"
AGEL_HOST="$host" sh "$here/push-landed.sh"
AGEL_HOST="$host" sh "$here/web-swap.sh"
AGEL_HOST="$host" sh "$here/run-then-web.sh"
AGEL_HOST="$host" "$root/ultimate/ultimate" self-test
