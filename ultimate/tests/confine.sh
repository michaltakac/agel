#!/bin/sh
# Opt-in confinement of bash, write and edit (ULTIMATE_CONFINE=1).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
if [ ! -x /usr/bin/sandbox-exec ] && ! command -v bwrap >/dev/null 2>&1; then echo "confine: skipped (neither sandbox-exec nor bwrap)"; exit 0; fi
work=$(mktemp -d)
# outside every root: not under the project, the working directory or a temp directory
out="$here/.confine-out.$$"
mkdir -p "$out"
trap 'rm -rf "$work" "$out"' EXIT
files=$(sed "s|^|$root/ultimate/|" "$root/ultimate/manifest")
# shellcheck disable=SC2086
CONFINE_CWD="$work" CONFINE_OUT="$out" ULTIMATE_CONFINE=1 $host $files "$here/check.agel" "$here/confine-test.agel" </dev/null
