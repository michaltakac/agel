#!/bin/sh
# End-to-end scenario for Ultimate in Agel on the scripted provider:
# @ultimate remembers a fact and starts an isolated branch; the coordinator
# reads, asks a scout subagent, edits, commits and submits; the lander
# merges, runs the check and lands on main; @ultimate wakes, runs codemode,
# and a second process replays the journal and continues.
#
#   sh ultimate/tests/scenario.sh              # Rust host
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/scenario.sh
#   AGEL_HOST2="seeds/nim/agel host" sh ultimate/tests/scenario.sh   # Nim replays Rust's journal
#   BLESS=1 sh ultimate/tests/scenario.sh      # rewrite expected.txt
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
# AGEL_HOST2: the host of the second process, to replay a journal the first
# host wrote (cross-host replay).
host2=${AGEL_HOST2:-$host}
case "$host2" in /*) ;; *) host2="$root/$host2" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-scenario.XXXXXX")
# Never the real logins: Claude Code's, the Codex CLI's and Pi's stay out.
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
export GIT_AUTHOR_NAME=Agel GIT_AUTHOR_EMAIL=agel@example.invalid
export GIT_COMMITTER_NAME=Agel GIT_COMMITTER_EMAIL=agel@example.invalid
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
export ULTIMATE_TODAY=2026-01-01 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$work/project" "$work/user"
(
  cd "$work/project"
  git init -q -b main
  printf '#!/bin/sh\necho hello\n' > hello.sh
  printf 'out=$(NAME=Ada sh hello.sh)\n[ "$out" = "Hello, Ada!" ] || { echo "got: $out"; exit 1; }\necho check ok\n' > check.sh
  git add -A && git commit -qm init
)
printf '{"lander": {"checks": ["sh check.sh"]}}\n' > "$work/user/settings.json"
run() {
  AGEL_HOST="${RUN_HOST:-$host}" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" \
    --user-dir "$work/user" --script "$here/scenario/script.agel" "$@"
}
{
  echo "== first process"
  run --input "Make hello.sh greet people by name."
  echo "== second process (replays the journal)"
  RUN_HOST="$host2" run --input "What did we do?"
  echo "== main after landing"
  git -C "$work/project" log --oneline main
  cat "$work/project/hello.sh"
} > "$work/out.txt" 2>&1
sed "s|$work|WORK|g" "$work/out.txt" > "$work/normalized.txt"
cp "$work/home/journal.agel" "${JOURNAL_COPY:-/dev/null}" 2>/dev/null || true
if [ "${BLESS:-}" = 1 ]; then cp "$work/normalized.txt" "$here/scenario/expected.txt"; echo "blessed"; exit 0; fi
if diff -u "$here/scenario/expected.txt" "$work/normalized.txt"; then echo "scenario: ok"; else echo "scenario: FAIL"; exit 1; fi
