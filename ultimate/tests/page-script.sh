#!/bin/sh
# The page's scripts parse. /ext.js is every extension's browser code in one
# file, so one bad string in one extension would stop them all, and nothing on
# the server would notice. Without node to parse with, it says it skipped.
#   sh ultimate/tests/page-script.sh
set -eu
name=page-script
. "$(dirname "$0")/lib-web.sh"
if ! command -v node > /dev/null; then echo "page-script: skipped, no node to parse with"; exit 0; fi
(cd "$work/project" && git init -q -b main)
printf '(ultimate "Hello.")' > "$work/script.agel"
start "$work/script.agel"
for script in ui.js ext.js; do
  curl -s "$url/$script" > "$work/$script.cjs"
  [ -s "$work/$script.cjs" ] || fail "/$script is empty"
  node --check "$work/$script.cjs" 2> "$work/problem" || fail "/$script does not parse: $(head -4 "$work/problem")"
done
echo "page-script: ok"
