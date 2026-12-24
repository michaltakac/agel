#!/bin/sh
# The Shortcuts tab, as the original's: commands by extension with record,
# turn off and reset; the map in the user's settings.json, spliced in so the
# rest of the file stays; a hand edit applied live; conflicts and keys the
# browser keeps as problems; the other keys, read-only.
#   sh ultimate/tests/shortcuts.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/shortcuts.sh
set -eu
name=shortcuts
. "$(dirname "$0")/lib-web.sh"
settings="$work/user/settings.json"
printf '{\n  "bashTimeoutSeconds": 77,\n  "ratio": 0.25\n}\n' > "$settings"
start "$here/web/script.agel"
watch '?surface=system'
page=$(get '/?surface=system')
expect "$page" 'data-shortcut="action:sidebar" data-state="default" data-bound="yes"' "the sidebar's row"
expect "$page" 'class="section-label">pause</h3>' "a group per extension"
expect "$page" 'data-shortcut-record="action:sidebar"' "record"
expect "$page" 'data-shortcut-others' "the other keys"

post /api/shortcut-set '{"id": "action:sidebar", "keys": "shift+mod+s"}'
wait_for '"action:sidebar": *"mod+shift+s"' "$settings"
grep -q '"ratio": 0.25' "$settings" || fail "the rest of settings.json changed: $(cat "$settings")"
wait_for 'data: event keys' "$work/events"
wait_for '"mod+shift+s":"action:sidebar"' "$work/events"
page=$(get /)
refuse "$page" '"mod+b":"action:sidebar"' "the old key"
expect "$page" '<kbd>⇧</kbd><kbd>S</kbd>' "the palette's new keys"

# ---- problems: a conflict, a key the browser keeps
post /api/shortcut-set '{"id": "action:panel", "keys": "mod+shift+s"}'
expect "$(get '/?surface=system')" 'only one of them runs' "the conflict"
post /api/shortcut-set '{"id": "action:panel", "keys": "mod+w"}'
expect "$(get '/?surface=system')" 'the browser keeps it to close tab' "the browser's key"

# ---- turn off, a hand edit, reset
post /api/shortcut-set '{"id": "action:panel", "keys": ""}'
wait_for '"action:panel": *null' "$settings"
expect "$(get '/?surface=system')" 'data-shortcut="action:panel" data-state="off"' "off"
printf '{"shortcuts": {"action:sidebar": "mod+shift+e", "action:panel": 7}, "ratio": 0.25}\n' > "$settings"
wait_for '"mod+shift+e":"action:sidebar"' "$work/events"
expect "$(get '/?surface=system')" 'data-shortcut="action:panel" data-state="default"' "an entry that is no key"
post /api/shortcut-set '{"id": "action:sidebar", "keys": "mod+b"}'
n=0; while grep -q 'action:sidebar' "$settings"; do n=$((n + 1)); [ $n -lt 200 ] || fail "the default keys did not reset the row"; sleep 0.05; done
post /api/shortcut-set '{"id": "action:theme", "keys": "mod+shift+l"}'
post /api/shortcuts-reset '{}'
n=0; while grep -q 'action:theme' "$settings"; do n=$((n + 1)); [ $n -lt 200 ] || fail "reset all"; sleep 0.05; done
grep -q '"action:panel": *7' "$settings" || fail "reset all dropped the entry to fix"
echo "shortcuts: ok"
