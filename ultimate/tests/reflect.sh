#!/bin/sh
# Reflection: @ultimate reads its own layers with (reflect), finds where one
# of its definitions is, runs the language gate with (check-language) on a
# source tree, breaks the Nim seed's multiplication there (the gate refuses
# it, whichever seed this Ultimate runs on), and puts it back.
#
#   sh ultimate/tests/reflect.sh                                # the Rust seed
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/reflect.sh   # the Nim seed
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
command -v nim >/dev/null || { echo "reflect: skipped (no nim)"; exit 0; }
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-reflect.XXXXXX")
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
export ULTIMATE_TODAY=2026-01-01 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$work/project" "$work/src/seeds/nim"
git -C "$work/project" init -q -b main
# a source tree with the Nim seed and the corpus only: the Rust and
# bootstrap checks are named as skipped
cp -R "$root/conformance" "$work/src/conformance"
cp "$root/seeds/nim/agel.nim" "$work/src/seeds/nim/"
file="$work/src/seeds/nim/agel.nim"
from='checkedMul(total, expectInt("\*"' to='checkedMul(total + 1, expectInt("*"'
grep -q "$from" "$file" || { echo "reflect: the multiply line moved; update the test"; exit 1; }
mkdir -p "$work/edits"; export HOST_EDITS="$work/edits"
printf "cp '%s' '%s.right' && sed 's/%s/%s/' '%s.right' > '%s'\n" "$file" "$file" "$from" "$to" "$file" "$file" > "$work/edits/wrong.sh"
printf "mv '%s.right' '%s'\n" "$file" "$file" > "$work/edits/undo.sh"
AGEL_HOST="$host" ULTIMATE_HOST_SOURCE="$work/src" "$root/ultimate/ultimate" run \
  --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --script "$here/reflect/script.agel" --input "Look at yourself." > "$work/out.txt" 2>&1 || { cat "$work/out.txt"; echo "reflect: FAIL (exit)"; exit 1; }
j="$work/home/journal.agel"
fail() { tail -c 6000 "$j"; echo "reflect: FAIL ($1)"; exit 1; }
case "$host" in *" host") kind=nim ;; *) kind=rust ;; esac
grep -q "running on the $kind seed" "$j" || fail "the overview does not name the $kind seed"
grep -q "skipped: rust seed: conformance" "$j" || fail "the missing Rust tree is not named as skipped"
grep -q 'extensions/reflect.agel:[0-9]' "$j" || fail "where reflect-overview is defined"
grep -q 'Used in the core:' "$j" || fail "the senders of reflect-overview"
grep -q 'Nim seed:\\nseeds/nim/agel.nim:[0-9]*:  hostWord(\\"text/find\\"' "$j" || fail "text/find in the Nim seed's host table"
[ "$(grep -c 'The language gate passed' "$j")" = 2 ] || fail "the gate did not pass twice"
grep -q 'The language gate failed at nim seed: conformance' "$j" || fail "the wrong seed was not refused"
echo "reflect: ok ($kind)"
