#!/bin/sh
# Cloud backups in the original's format against a local Worker
# (bench/cloud-worker.py speaks the protocol): two machines back up one project, the second is refused
# on a stale parent and forces; the backup restores into a fresh home with
# its ultimate/* branches; another snapshot key, a running Ultimate and a
# tampered chunk are refused; Join checks the token before storing it.
#   sh ultimate/tests/cloud.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/cloud.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-cloud.XXXXXX")
pids=""
cleanup() {
  for p in $pids; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done || true
  [ -n "${KEEP:-}" ] || rm -rf "$work"
}
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { echo "cloud: FAIL: $*"; for f in "$work"/*.out; do echo "--- $f"; tail -30 "$f"; done; exit 1; }
expect() { printf '%s' "$1" | grep -q -- "$2" || fail "$3: no '$2'"; }
wait_for() { # pattern file
  n=0
  until grep -q -- "$1" "$2" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 400 ] || fail "timed out waiting for '$1' in $(basename "$2")"; sleep 0.05
  done
}
mkdir -p "$work/project" "$work/user" "$HOME"
(cd "$work/project" && git init -q -b main && echo hi > a.txt && git add -A &&
 git -c user.name=t -c user.email=t@example.com commit -qm init &&
 git remote add origin git@github.com:Owner/Repo.git && git branch ultimate/work)

# the Worker holds raw sealed bytes, which Agel's sockets can't carry: a Python stand-in
python3 "$root/bench/cloud-worker.py" > "$work/worker.out" 2>&1 &
pids="$pids $!"
wait_for '^worker: ' "$work/worker.out"
base=$(sed -n 's|^worker: ||p' "$work/worker.out")
worker="ws://${base#http://}"
printf '{"cloud": {"url": "%s", "machine": "mac-a"}}' "$worker" > "$work/user/settings.json"
export ULTIMATE_CLOUD_TOKEN=cloud-token ULTIMATE_CLOUD_SNAPSHOT_KEY=correct-horse

start_server() { # name, then env assignments for the server
  name=$1; shift
  env "$@" AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "$work/project" \
    --home "$work/$name-home" --user-dir "$work/user" --provider scripted --script "$here/ext/cloud-script.agel" > "$work/$name.out" 2>&1 &
  pid=$!; pids="$pids $pid"
  n=0
  until grep -q '^Ultimate: http' "$work/$name.out" 2>/dev/null; do
    n=$((n + 1)); [ $n -lt 100 ] || fail "$name did not start"; sleep 0.1
  done
  url=$(sed -n 's/^Ultimate: //p' "$work/$name.out" | head -1)
  curl -s -N --max-time 300 "$url/events" > "$work/$name.events" &
  pids="$pids $!"
  wait_for 'event: hello' "$work/$name.events"
  sid=$(grep -m1 -A1 'event: hello' "$work/$name.events" | sed -n 's/^data: //p')
}
post() { # path json
  body=$(printf '%s' "$2" | sed "s/}\$/, \"stream\": \"$sid\"}/")
  code=$(curl -s --max-time 30 -o "$work/last-post" -w '%{http_code}' -H 'Content-Type: application/json' -d "$body" "$url$1")
  case "$code" in 2*) ;; *) fail "POST $1 answered $code: $(cat "$work/last-post")" ;; esac
}
stop() { kill "$pid"; wait "$pid" 2>/dev/null || true; }

# ---- machine A backs up
start_server a
post /api/dialog '{"name": "cloud"}'
wait_for 'github.com/owner/repo' "$work/a.events"
wait_for 'none yet' "$work/a.events"
expect "$(curl -s "$url/")" 'no backup yet' "status chip"
post /api/cloud-backup '{}'
wait_for '"parent"' "$work/a-home/cloud-backup.json"
wait_for 'just now · mac-a' "$work/a.events"
expect "$(curl -s "$url/")" 'backed up just now' "status chip after"
wait_for 'cloud-backup done' "$work/a-home/journal.agel"
id_a=$(sed 's/.*"parent":"\([^"]*\)".*/\1/' "$work/a-home/cloud-backup.json")
register=$(curl -s -H 'Authorization: Bearer cloud-token' "$base/sync/register")
expect "$register" '"key":"github.com/owner/repo"' "register key"
expect "$register" "\"id\":\"$id_a\"" "register latest"
expect "$register" '"machine":"mac-a"' "register machine"
p=$(printf 'github.com/owner/repo' | (shasum -a 256 2>/dev/null || sha256sum) | cut -d' ' -f1)
curl -s -H 'Authorization: Bearer cloud-token' -o "$work/manifest.obj" "$base/sync/snapshots/$p/$id_a/manifest"
[ -s "$work/manifest.obj" ] || fail "no manifest object"
if grep -aq 'createdAt\|github.com' "$work/manifest.obj"; then fail "the manifest is readable on the Worker"; fi
[ "$(curl -s -o /dev/null -w '%{http_code}' "$base/sync/snapshots/$p/$id_a/manifest")" = 401 ] || fail "objects without the token"
curl -s -H 'Authorization: Bearer cloud-token' "$base/sync/snapshots/$p/$id_a/bundle-0" | grep -q . || fail "no branches bundle"
grep -q 'correct-horse\|cloud-token' "$work/a.out" "$work/a-home/journal.agel" && fail "a secret reached the log or journal"
[ ! -f "$work/a-home/cloud/auth" ] || case "$(ls -l "$work/a-home/cloud/auth")" in -rw-------*) ;; *) fail "auth header file is readable by others" ;; esac
# the restore refuses while this Ultimate runs
if AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$work/project" --user-dir "$work/user" --home "$work/a-home" --yes > "$work/locked.out" 2>&1; then fail "restore ran beside a live Ultimate"; fi
grep -q 'is running on this home' "$work/locked.out" || fail "lock message: $(cat "$work/locked.out")"
stop

# ---- machine B: refused on a stale parent, then forces
start_server b ULTIMATE_CLOUD_MACHINE=mac-b
post /api/dialog '{"name": "cloud"}'
post /api/cloud-backup '{}'
wait_for 'warn-text">conflict' "$work/b.events"
expect "$(curl -s "$url/")" 'backup refused' "status chip refused"
wait_for 'Back up anyway' "$work/b.events"
wait_for 'mac-a backed up this project after your last backup' "$work/b.events"
wait_for 'cloud-backup failed' "$work/b-home/journal.agel"
grep -q 'cloud-backup failed .* "conflict"' "$work/b-home/journal.agel" || fail "conflict reason: $(grep cloud-backup "$work/b-home/journal.agel")"
[ ! -f "$work/b-home/cloud-backup.json" ] || fail "a refused backup became the parent"
post /api/cloud-backup '{"force": "true"}'
wait_for '"parent"' "$work/b-home/cloud-backup.json"
id_b=$(sed 's/.*"parent":"\([^"]*\)".*/\1/' "$work/b-home/cloud-backup.json")
[ "$id_b" != "$id_a" ] || fail "force made no new backup"
expect "$(curl -s -H 'Authorization: Bearer cloud-token' "$base/sync/register")" "\"id\":\"$id_b\"" "forced latest"
# B's parent is now the latest: a plain backup goes through
post /api/cloud-backup '{}'
n=0; until [ "$(grep -c 'cloud-backup done' "$work/b-home/journal.agel")" -ge 2 ]; do n=$((n+1)); [ $n -lt 400 ] || fail "second backup from B"; sleep 0.05; done
# an agent backs up through the backup tool
post /api/submit '{"text": "Back the project up", "mode": "steer"}'
wait_for 'Backed up\.' "$work/b-home/journal.agel"
grep -q 'Backed up [0-9.]*k*B as ' "$work/b-home/journal.agel" || fail "the backup tool: $(grep -i 'backed up' "$work/b-home/journal.agel" | head -3)"
[ "$(grep -c 'cloud-backup done' "$work/b-home/journal.agel")" -ge 3 ] || fail "the agent's backup was not recorded"
id_b=$(sed 's/.*"parent":"\([^"]*\)".*/\1/' "$work/b-home/cloud-backup.json")
# Join: a wrong token is refused before anything is stored
post /api/dialog '{"name": "cloud-join"}'
post /api/cloud-join "{\"url\": \"$worker\", \"machine\": \"mac-b\", \"token\": \"wrong\", \"key\": \"k\"}"
wait_for 'The cloud refused the token' "$work/b.events"
[ ! -f "$work/user/secrets.json" ] || ! grep -q wrong "$work/user/secrets.json" || fail "a refused token was stored"
post /api/cloud-join "{\"url\": \"$worker\", \"machine\": \"mac-b\", \"token\": \"cloud-token\", \"key\": \"correct-horse\"}"
wait_for 'Joined. The cloud knows project' "$work/b.events"
stop
cp "$work/b-home/journal.agel" "$work/b-journal.agel"

# ---- restore into a fresh home; the deleted branch comes back
git -C "$work/project" branch -D ultimate/work -q
AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$work/project" --user-dir "$work/user" --home "$work/c-home" --dry-run > "$work/dry.out" 2>&1 || fail "dry run: $(cat "$work/dry.out")"
grep -q "verified $id_b from mac-b" "$work/dry.out" || fail "dry run said: $(cat "$work/dry.out")"
[ ! -f "$work/c-home/journal.agel" ] || fail "the dry run wrote the home"
AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$work/project" --user-dir "$work/user" --home "$work/c-home" > "$work/restore.out" 2>&1 || fail "restore: $(cat "$work/restore.out")"
grep -q "Restored $id_b (from mac-b)" "$work/restore.out" || fail "restore said: $(cat "$work/restore.out")"
# B commits records after its snapshot: the restored journal is a prefix of B's
size=$(wc -c < "$work/c-home/journal.agel" | tr -d ' ')
[ "$size" -gt 100 ] || fail "the restored journal is empty"
[ "$(head -c "$size" "$work/b-journal.agel" | (shasum -a 256 2>/dev/null || sha256sum) | cut -d' ' -f1)" = "$( (shasum -a 256 2>/dev/null || sha256sum) < "$work/c-home/journal.agel" | cut -d' ' -f1)" ] || fail "the restored journal is not B's"
git -C "$work/project" rev-parse -q --verify refs/heads/ultimate/work > /dev/null || fail "the ultimate/work branch was not restored"
grep -q "\"parent\":\"$id_b\"" "$work/c-home/cloud-backup.json" || fail "the restored home's parent"
# the snapshot carries the original's database: --sqlite writes only that
if command -v sqlite3 > /dev/null; then
  AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$work/project" --user-dir "$work/user" --home "$work/s-home" --sqlite "$work/b.sqlite" > "$work/sqlite.out" 2>&1 || fail "restore --sqlite: $(cat "$work/sqlite.out")"
  [ "$(sqlite3 "$work/b.sqlite" 'pragma integrity_check')" = ok ] || fail "the backup's database fails its integrity check"
  [ "$(sqlite3 "$work/b.sqlite" "select count(*) from entries where json_extract(record, '\$.kind') = 'pi.user'")" -ge 1 ] || fail "the backup's database has no user entries"
  [ ! -e "$work/s-home/journal.agel" ] || fail "restore --sqlite wrote a home"
fi
# a second restore over a home with a journal needs --yes, then moves it aside
if AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$work/project" --user-dir "$work/user" --home "$work/c-home" > "$work/again.out" 2>&1; then fail "restore replaced a home without --yes"; fi
grep -q 'run again with --yes' "$work/again.out" || fail "no --yes hint: $(cat "$work/again.out")"
AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$work/project" --user-dir "$work/user" --home "$work/c-home" --yes > "$work/again.out" 2>&1 || fail "restore --yes: $(cat "$work/again.out")"
aside=$(sed -n 's/^The previous state is in //p' "$work/again.out")
[ -f "$aside/journal.agel" ] || fail "the old state was not kept aside ($aside)"

# ---- another snapshot key, and a tampered chunk
if ULTIMATE_CLOUD_SNAPSHOT_KEY=wrong AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$work/project" --user-dir "$work/user" --home "$work/d-home" --dry-run > "$work/wrong.out" 2>&1; then fail "another key restored"; fi
grep -q 'integrity check failed' "$work/wrong.out" || fail "wrong key said: $(cat "$work/wrong.out")"
curl -s -H 'Authorization: Bearer cloud-token' -o "$work/db-0.obj" "$base/sync/snapshots/$p/$id_b/db-0"
perl -e 'local $/; open F, "<", $ARGV[0] or die; binmode F; my $d = <F>; substr($d, 20, 1) = chr(ord(substr($d, 20, 1)) ^ 1); open O, ">", $ARGV[0] or die; binmode O; print O $d' "$work/db-0.obj"
curl -s -X PUT -H 'Authorization: Bearer cloud-token' --data-binary @"$work/db-0.obj" "$base/sync/snapshots/$p/$id_b/db-0" > /dev/null
if AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$work/project" --user-dir "$work/user" --home "$work/d-home" --dry-run > "$work/tamper.out" 2>&1; then fail "a tampered chunk restored"; fi
grep -q 'integrity check failed' "$work/tamper.out" || fail "tamper said: $(cat "$work/tamper.out")"
# a chunk from another backup in its place is refused too
curl -s -H 'Authorization: Bearer cloud-token' "$base/sync/snapshots/$p/$id_a/db-0" |
  curl -s -X PUT -H 'Authorization: Bearer cloud-token' --data-binary @- "$base/sync/snapshots/$p/$id_b/db-0" > /dev/null
if AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$work/project" --user-dir "$work/user" --home "$work/d-home" --dry-run > "$work/swap.out" 2>&1; then fail "a swapped chunk restored"; fi
grep -q 'integrity check failed' "$work/swap.out" || fail "swap said: $(cat "$work/swap.out")"

# ---- a later chapter backs up as <key>@<name>, with its record in its own
# folder, and restores into that chapter's folder
mkdir -p "$work/e-home/chapters/two"
printf '{"active":"two","chapters":[{"name":"the-beginning"},{"name":"two"}]}' > "$work/e-home/chapters.json"
start_server e
expect "$(curl -s "$url/")" 'chapter 2 · two' "chapter chip"
post /api/cloud-backup '{}'
wait_for '"parent"' "$work/e-home/chapters/two/cloud-backup.json"
[ -e "$work/e-home/cloud-backup.json" ] && fail "a later chapter wrote the first chapter's record"
[ -e "$work/e-home/chapters/two/journal.agel" ] || fail "the chapter's journal is not in its folder"
expect "$(curl -s -H 'Authorization: Bearer cloud-token' "$base/sync/register")" '"key":"github.com/owner/repo@two"' "chapter key"
stop
AGEL_HOST="$host" "$root/ultimate/ultimate" restore --project "$work/project" --user-dir "$work/user" --home "$work/f-home" "github.com/owner/repo@two" > "$work/chapter.out" 2>&1 || fail "chapter restore: $(cat "$work/chapter.out")"
grep -q 'chapter two, now active' "$work/chapter.out" || fail "chapter restore said: $(cat "$work/chapter.out")"
[ -s "$work/f-home/chapters/two/journal.agel" ] || fail "the chapter was not restored into its folder"
expect "$(cat "$work/f-home/chapters.json")" '"active":"two"' "restored chapters.json"

echo "cloud: ok ($id_a, $id_b, chapter two)"
