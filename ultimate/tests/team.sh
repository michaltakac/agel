#!/bin/sh
# A project set up as the original's own repository is: extensions from the
# user directory (one that adds a tool, one that does not read), worktree
# setup with ULTIMATE_SOURCE, the shipped reviewer leading a team of
# reviewer-* definitions at once, lander checks with a concurrent group and
# a timeout, and a push to the remote after landing.
#
#   sh ultimate/tests/team.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/team.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-team.XXXXXX")
# Never the real logins: Claude Code's, the Codex CLI's and Pi's stay out.
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
mkdir -p "$HOME"
trap '[ -n "${KEEP:-}" ] || rm -rf "$work"' EXIT
export GIT_AUTHOR_NAME=Agel GIT_AUTHOR_EMAIL=agel@example.invalid
export GIT_COMMITTER_NAME=Agel GIT_COMMITTER_EMAIL=agel@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
fail() { echo "team: FAIL: $*"; echo "--- output"; cat "$work/out.txt"; exit 1; }
git init -q --bare "$work/remote.git"
mkdir -p "$work/project" "$work/user/agents" "$work/user/extensions"
(
  cd "$work/project"
  git init -q -b main
  printf '#!/bin/sh\necho hello\n' > hello.sh
  printf 'setup-ran\nsource.txt\n' > .gitignore
  git add -A && git commit -qm init
  git remote add origin "$work/remote.git" && git push -q origin main
)
cat > "$work/user/settings.json" <<'JSON'
{
  "isolates": {"worktree": {"setup": ["touch setup-ran", "printf '%s\\n' \"$ULTIMATE_SOURCE\" > source.txt"]}},
  "lander": {
    "checks": ["sh ./hello.sh", [{"command": "sh hello.sh", "timeout": 60}, "test -f setup-ran"]],
    "push": "origin"
  }
}
JSON
for name in a b; do
  printf -- '---\nname: reviewer-%s\ndescription: Reviewer %s.\ntools: [read]\n---\nReview the range.\n' "$name" "$name" > "$work/user/agents/reviewer-$name.md"
done
cat > "$work/user/extensions/hello.agel" <<'AGEL'
(defextension "hello" "A user extension that adds a tool." #t)
(deftool "hello" #t "- (hello who): greets from a user extension."
  (fn (ctx args) (ok (cat "hello from extension, " (text-of (car args))))))
(grant "hello" '("coordinator"))
AGEL
printf '(defextension "broken" "Does not read." #t)\n(def oops (fn (x)\n' > "$work/user/extensions/broken.agel"

AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$work/home" \
  --user-dir "$work/user" --script "$here/team/script.agel" --input "Make hello.sh greet people by name." \
  > "$work/out.txt" 2>&1 || fail "run failed"
journal=$(cat "$work/home/journal.agel")
expect() { printf '%s' "$journal" | grep -q -- "$1" || fail "$2: no '$1' in the journal"; }
expect "hello from extension, coordinator" "user extension tool"
expect "$work/project" "worktree setup (ULTIMATE_SOURCE)"
expect "Available definitions: reviewer-a, reviewer-b" "review team brief"
expect "(reviewer-a) answered" "reviewer-a ran"
expect "(reviewer-b) answered" "reviewer-b ran"
expect "passed: sh hello.sh & test -f setup-ran" "concurrent check group"
expect "pushed to origin" "lander push"
expect "load error in .*broken.agel" "load error reported"
[ "$(git -C "$work/remote.git" rev-parse main)" = "$(git -C "$work/project" rev-parse main)" ] || fail "remote main is not the landed main"
git -C "$work/project" show main:hello.sh | grep -q 'NAME:-world' || fail "the change did not land"
echo "team: ok"
