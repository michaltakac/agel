#!/bin/sh
# Host swap, under the supervisor: @ultimate edits the source of the Agel
# host it runs on and calls (rebuild-host). The supervisor builds the host,
# runs the conformance corpus and the self-test on it, and restarts the core
# on it (host generation 1). Then a host that builds but multiplies wrongly
# (the conformance corpus refuses it) and one that does not build; the
# conversation continues on generation 1.
#
#   sh ultimate/tests/host-swap.sh                              # the Rust seed
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/host-swap.sh  # the Nim seed
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-host-swap.XXXXXX")
# Never the real logins: Claude Code's, the Codex CLI's and Pi's stay out.
export CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}" RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
export ULTIMATE_TODAY=2026-01-01 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$work/project" "$work/clone/extensions" "$work/src"
git -C "$work/project" init -q -b main
for f in $(cat "$root/ultimate/manifest") manifest codemode-lib.agel supervisor.agel ultimate-supervised; do
  cp "$root/ultimate/$f" "$work/clone/$f"
done
cp -R "$root/ultimate/agents" "$work/clone/agents"
# a copy of the host's source for the seed under test, and the edits
# @ultimate makes to it: edit.sh (harmless), wrong.sh (builds, but * starts
# from 2, so the conformance corpus refuses it), undo.sh, broken.sh
cp -R "$root/conformance" "$work/src/conformance"
mkdir -p "$work/edits"; export HOST_EDITS="$work/edits"
case "$host" in
  *" host")
    kind=nim file="$work/src/seeds/nim/agel.nim" comment='#'
    mkdir -p "$work/src/seeds/nim"; cp "$root/seeds/nim/agel.nim" "$file"
    from='checkedMul(total, expectInt("\*"' to='checkedMul(total + 1, expectInt("*"'
    built="$work/home/hosts/1/agel" ;;
  *)
    kind=rust file="$work/src/crates/agel-core/src/eval.rs" comment='//'
    cp "$root/Cargo.toml" "$root/Cargo.lock" "$work/src/"
    cp -R "$root/crates" "$root/bootstrap" "$work/src/"
    cp -R "$root/examples" "$work/src/"
    from='integer_fold("\*", arguments, 1,' to='integer_fold("*", arguments, 2,'
    built="$work/home/hosts/1/agel-host" ;;
esac
grep -q "$from" "$file" || { echo "host-swap ($kind): the multiply line moved; update the test"; exit 1; }
printf "printf '\\n%s rebuilt by Ultimate in Agel\\n' >> '%s'\n" "$comment" "$file" > "$work/edits/edit.sh"
printf "cp '%s' '%s.right' && sed 's/%s/%s/' '%s.right' > '%s'\n" "$file" "$file" "$from" "$to" "$file" "$file" > "$work/edits/wrong.sh"
printf "mv '%s.right' '%s'\n" "$file" "$file" > "$work/edits/undo.sh"
printf "printf 'this does not build(\\n' >> '%s'\n" "$file" > "$work/edits/broken.sh"
AGEL_HOST="$host" ULTIMATE_CLONE="$work/clone" ULTIMATE_HOST_SOURCE="$work/src" "$work/clone/ultimate-supervised" run \
  --project "$work/project" --home "$work/home" --user-dir "$work/user" \
  --script "$here/host-swap/script.agel" --input "Rebuild your host twice." > "$work/out.txt" 2>&1 || { cat "$work/out.txt"; echo "host-swap: FAIL (exit)"; exit 1; }
fail() { cat "$work/out.txt"; echo "host-swap ($kind): FAIL ($1)"; exit 1; }
journal="$work/home/journal.agel"
grep -q "supervisor: swapped to host generation 1 ($kind)" "$work/out.txt" || fail "no host swap"
grep -q "the new host failed at conformance" "$work/out.txt" || fail "the wrong host was not refused"
grep -q "host 1 swapped" "$work/home/changes.agel" || fail "the changes log has no swap"
grep -q "host 2 refused-at-conformance" "$work/home/changes.agel" || fail "the changes log has no refusal"
grep -q "the new host failed at build" "$work/out.txt" || fail "the broken host was not refused"
[ -x "$built" ] || fail "no built host at $built"
[ "$(ls "$work/home/hosts" | grep -c '^[0-9]')" = 1 ] || fail "refused hosts left behind: $(ls "$work/home/hosts")"
[ "$(head -1 "$work/home/host-good")" = "$built" ] || fail "host-good is $(cat "$work/home/host-good")"
grep -q "Host changed: the $kind host was rebuilt" "$journal" || fail "no Host changed entry"
grep -q "Host rebuild failed at conformance" "$journal" || fail "no conformance failure entry"
grep -q "Host rebuild failed at build" "$journal" || fail "no build failure entry"
[ "$(grep -c "$built" "$journal")" -ge 2 ] || fail "the core did not run on the rebuilt host both times"
grep -q "neither refused host ran" "$journal" || fail "conversation did not finish"
[ -n "${SHOW:-}" ] && cat "$work/out.txt"
echo "host-swap ($kind): ok"
