#!/bin/sh
# Code mode calls the conversation's tools, as the original's tools.<name>:
# a script reads a file, loops over bash calls, catches a failed call,
# waits on an asynchronous subagent, and is refused tools it lacks,
# codemode itself and malformed calls.
#   sh ultimate/tests/codemode.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/codemode.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-codemode.XXXXXX")
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME" "$work/project"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
fail() { echo "codemode: FAIL: $*"; echo "--- output"; cat "$work/out.txt"; exit 1; }
printf 'alpha\n' > "$work/project/a.txt"; printf 'bravo!\n' > "$work/project/b.txt"
AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" \
  --script "$here/codemode/script.agel" --input "Use code mode." > "$work/out.txt" 2>&1 || fail "run failed"
out=$(cat "$work/out.txt")
expect() { printf '%s' "$out" | grep -q -- "$1" || fail "$2: no '$1'"; }
expect "codemode → got: alpha" "a script reads a file through the read tool"
expect "codemode → 6,7" "a script loops over bash calls"
expect "codemode → caught: tool/failed" "a failed call is caught"
expect "workspace is not one of your tools" "a tool the agent lacks is refused"
expect "codemode cannot call itself" "codemode refuses itself"
expect "tool takes a call as a list" "a malformed call is refused"
expect "codemode → scout says: Subagent #3 (scout) answered:" "a script waits on a subagent"
echo "codemode: ok"
