#!/bin/sh
# Measure Ultimate in Agel on one host: journal commit and replay at 1k and
# 10k entries, boot on a 10k journal, per-turn harness overhead on the
# scripted provider, and peak memory. Prints one JSON object per line.
#   sh bench/ultimate.sh                         # Rust host
#   AGEL_HOST="seeds/nim/agel host" sh bench/ultimate.sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
name=${HOST_NAME:-$(basename "$(echo "$host" | cut -d' ' -f1)")}
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-bench.XXXXXX")
trap 'rm -rf "$work"' EXIT
files=$(sed "s|^|$root/ultimate/|" "$root/ultimate/manifest")
export ULTIMATE_HOST_NAME="$name" ULTIMATE_TODAY=2026-01-01 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
rss() { # peak resident set in KiB and CPU ms, from /usr/bin/time -l (macOS)
  awk '/ real / { cpu = ($3 + $5) * 1000 } /maximum resident set size/ { rss = $1 / 1024 }
       END { printf "%d,\"cpuMs\":%d", rss, cpu }' "$1"
}
for n in ${SIZES:-1000 10000}; do
  # shellcheck disable=SC2086
  /usr/bin/time -l $host $files "$root/bench/ultimate-journal.agel" -- "$work/j$n" "$n" > "$work/out" 2> "$work/time"
  echo "{\"host\":\"$name\",\"bench\":\"journal\",$(sed 's/^{//; s/}$//' "$work/out"),\"peakRssKiB\":$(rss "$work/time")}"
done
mkdir -p "$work/project"
git -C "$work/project" init -q -b main
echo "line" > "$work/project/f.txt"
# Boot on the largest journal: replay plus layers, no inputs.
big=$(echo ${SIZES:-1000 10000} | awk '{ print $NF }')
/usr/bin/time -l env AGEL_HOST="$host" "$root/ultimate/ultimate" run --quiet --stats --project "$work/project" \
  --home "$work/j$big" --user-dir "$work/user" > "$work/out" 2> "$work/time"
echo "{\"bench\":\"boot\",\"journalEntries\":$big,$(tail -1 "$work/out" | sed 's/^{//; s/}$//'),\"peakRssKiB\":$(rss "$work/time")}"
# Turns: one input, T model turns each with one read call, then a final reply.
turns=${TURNS:-200}
{
  printf '(ultimate\n'
  i=0; while [ $i -lt "$turns" ]; do printf '  "```call\\n(read \\"f.txt\\")\\n```"\n'; i=$((i + 1)); done
  printf '  "Done.")\n'
} > "$work/script.agel"
printf '{"maxTurns": %d}\n' $((turns + 10)) > "$work/settings.json"
mkdir -p "$work/user" && cp "$work/settings.json" "$work/user/settings.json"
start=$(perl -MTime::HiRes=time -e 'printf "%d", time * 1000')
/usr/bin/time -l env AGEL_HOST="$host" "$root/ultimate/ultimate" run --quiet --stats --project "$work/project" \
  --home "$work/turns" --user-dir "$work/user" --script "$work/script.agel" --input "Read f.txt $turns times." > "$work/out" 2> "$work/time"
end=$(perl -MTime::HiRes=time -e 'printf "%d", time * 1000')
echo "{\"bench\":\"turns\",\"turns\":$((turns + 1)),\"wallMs\":$((end - start)),\"wallMsPerTurn\":$(( (end - start) / (turns + 1) )),$(tail -1 "$work/out" | sed 's/^{//; s/}$//'),\"peakRssKiB\":$(rss "$work/time")}"
