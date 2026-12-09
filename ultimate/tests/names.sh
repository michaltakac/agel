#!/bin/sh
# Every file in the manifest shares one namespace, so a top-level def with
# a name another file already uses replaces it for everyone. That is only
# right for a deliberate wrapper; this lists every name defined twice and
# fails on any not in the list below.
#
#   sh ultimate/tests/names.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
dir=$(cd "$here/.." && pwd)
allowed="anthropic-body openai-body start-job choose!" # fast.agel, backup.agel and ui-log.agel wrap these
dups=$(cd "$dir" && for f in $(cat manifest); do grep -o '^(def [^ ]*' "$f" | cut -c6- | sed "s|\$| $f|"; done |
  sort | awk '{c[$1]++; f[$1]=f[$1]" "$2} END {for (k in c) if (c[k]>1) print k":"f[k]}' | sort)
printf '%s\n' "$dups" | while IFS= read -r line; do
  [ -n "$line" ] || continue
  name=${line%%:*}
  case " $allowed " in *" $name "*) ;; *) echo "names: FAIL: $line"; exit 1 ;; esac
done
echo "names: ok ($(printf '%s\n' "$dups" | grep -c . || true) deliberate wrappers)"
