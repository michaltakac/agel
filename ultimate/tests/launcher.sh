#!/bin/sh
# The launcher: create a project and prompt its @ultimate, open a folder,
# clone (over a fake ssh), the paths and names it refuses, stop, wake, a core
# and a hard restart, and the same asked by another machine, only with
# launcher.allowRemote. Everything runs in a temporary HOME.
#   sh ultimate/tests/launcher.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/launcher.sh
set -eu
name=launcher
. "$(dirname "$0")/lib-servers.sh"
mkdir -p "$HOME/code/old" "$work/outside" "$work/user-far"
git init -q -b main "$work/repo.git"
git -C "$work/repo.git" commit -q --allow-empty -m init
# ssh that runs the command here
cat > "$work/ssh" <<'E'
#!/bin/sh
for last; do :; done
exec sh -c "$last"
E
chmod +x "$work/ssh"
export GIT_SSH_COMMAND="$work/ssh" GIT_SSH_VARIANT=simple
echo '{"launcher": {"projectsDir": "~/made", "allowedRoots": ["~/code"]}}' > "$work/user/settings.json"
start_server one
one=$url
open_stream "$work/events"
# launch OP JSON: posts, wants 200, leaves the answer in $last
launch() {
  code=$(curl -s --max-time 300 -o "$work/last" -w '%{http_code}' -H 'Content-Type: application/json' -d "$2" "$one/api/launcher-$1")
  last=$(cat "$work/last")
}
want() { [ "$code" = "$1" ] || fail "$2 answered $code: $last"; }
field() { sed "s/.*\"$1\":\"\([^\"]*\)\".*/\1/" "$work/last"; }

# ---- create, with a first prompt
launch start '{"mode": "new", "name": "fresh", "prompt": "Say hello"}'
want 200 "creating a project"
expect "$last" '"promptSent":true' "the prompt"
fresh=$(field url)
[ -d "$HOME/made/fresh/.git" ] || fail "no git repository in the new folder"
expect "$(curl -s "$fresh/api/project-stats")" "$(cd "$HOME/made/fresh" && pwd -P)" "the new instance serves its project"
home=$(ls -d "$HOME/.ultimate-agel/projects/fresh-"*)
wait_for 'Say hello' "$home/journal.agel"
grep -q '/made/fresh":true' "$work/user/trust.json" || fail "a new project is not trusted"
until_ok "the rail lists it" sh -c "curl -s '$one/api/projects' | grep -q '\"name\":\"fresh\"'"

# ---- open an existing folder; asked again, it is already running
launch start '{"mode": "existing", "path": "~/code/old"}'
want 200 "opening a folder"
old=$(field url)
launch start '{"mode": "existing", "path": "~/code/old"}'
want 200 "opening it again"
expect "$last" '"alreadyRunning":true' "already running"
[ "$(field url)" = "$old" ] || fail "a second instance was started"

# ---- clone; not trusted by itself
launch start "{\"mode\": \"clone\", \"url\": \"ssh://localhost$work/repo.git\"}"
want 200 "cloning"
[ -d "$HOME/made/repo/.git" ] || fail "no clone"
grep -q '/made/repo"' "$work/user/trust.json" && fail "a clone was trusted without being asked"

# ---- refusals
no() { launch start "$1"; want 409 "$1"; expect "$last" "$2" "$1"; }
no "{\"mode\": \"existing\", \"path\": \"$work/outside\"}" 'inside launcher.allowedRoots'
no '{"mode": "existing", "path": "~/nowhere"}' 'Not an existing project directory'
no '{"mode": "existing", "path": "~"}' 'Cannot launch'
no '{"mode": "new", "name": "../x"}' 'Choose a folder name'
no '{"mode": "new", "name": ".x"}' 'Choose a folder name'
no '{"mode": "new", "name": "fresh"}' 'already exists'
no '{"mode": "clone", "url": "file:///tmp/x"}' 'Use an https'
no '{"mode": "clone", "url": "--upload-pack=x"}' 'Use an https'
no '{"mode": "clone", "url": "ssh://localhost/no/such.git"}' 'git clone failed'
[ ! -e "$HOME/made/such" ] || fail "a failed clone left its folder"
launch stop "{\"root\": \"$work/project\"}"
want 409 "stopping this instance"; expect "$last" 'requires self' "stopping this instance"

# ---- a core restart keeps the instance, a hard one replaces its supervisor
sup=$(cat "$home/supervisor.pid")
launch restart '{"root": "~/made/fresh"}'
want 200 "a core restart"; expect "$last" '"mode":"core"' "a core restart"
wait_for 'supervisor: swapped to core generation 2' "$home/launch.err"
until_ok "it serves again" sh -c "curl -s '$one/api/projects' | grep -q '\"name\":\"fresh\"'"
[ "$(cat "$home/supervisor.pid")" = "$sup" ] || fail "a core restart replaced the supervisor"
wait_ready() { until_ok "$1 answers" sh -c "u=\$(cat '$work'/user/instances/*.json | grep -o '\"project\":\"[^\"]*$1\",\"url\":\"[^\"]*' | sed 's/.*\"url\":\"//'); [ -n \"\$u\" ] && curl -s -f -o /dev/null \"\$u/api/project-stats\""; }
wait_ready /made/fresh
launch restart '{"root": "~/made/fresh", "hard": true}'
want 200 "a hard restart"; expect "$last" '"mode":"supervisor"' "a hard restart"
[ "$(cat "$home/supervisor.pid")" != "$sup" ] || fail "a hard restart kept the supervisor"
kill -0 "$sup" 2>/dev/null && fail "the old supervisor still runs"

# ---- stop and wake
launch stop '{"root": "~/made/fresh"}'
want 200 "stopping"
kill -0 "$(cat "$home/supervisor.pid")" 2>/dev/null && sleep 2
kill -0 "$(cat "$home/supervisor.pid")" 2>/dev/null && fail "the supervisor still runs after stop"
expect "$(curl -s "$one/api/launcher")" '"name":"fresh"' "the stopped list"
post /api/dialog '{"name": "launcher"}'
wait_for 'data-post="/api/launcher-wake"' "$work/events"
launch wake "{\"root\": \"$HOME/made/fresh\", \"stream\": \"$sid\"}"
want 200 "waking"
wait_for 'event open-project' "$work/events"
grep -q 'Say hello' "$home/journal.agel" || fail "waking lost the project's state"

# ---- another machine asks: refused until this one allows it
printf '{"remotes": {"studio": {"app": "%s"}}, "cloud": {"machine": "desk"}}' "$one" > "$work/user-far/settings.json"
AGEL_HOST="$host" "$root/ultimate/ultimate" web --port 0 --no-open --project "$work/outside" --home "$work/far-home" \
  --user-dir "$work/user-far" --provider scripted > "$work/far.out" 2>&1 &
pids="$pids $!"
wait_for '^Ultimate: http://127' "$work/far.out"
far=$(sed -n 's/^Ultimate: //p' "$work/far.out" | head -1)
far() { code=$(curl -s --max-time 300 -o "$work/last" -w '%{http_code}' -H 'Content-Type: application/json' -d "$2" "$far/api/launcher-$1"); last=$(cat "$work/last"); }
far stop '{"root": "~/code/old", "machine": "studio"}'
want 409 "a remote stop"; expect "$last" 'Remote launch is disabled' "a remote stop"
echo '{"launcher": {"projectsDir": "~/made", "allowedRoots": ["~/code"], "allowRemote": true}}' > "$work/user/settings.json"
far stop '{"root": "~/code/old", "machine": "studio"}'
want 200 "an allowed remote stop"; expect "$last" '"machine":"studio"' "an allowed remote stop"
far stop '{"root": "~/code/old", "machine": "nobody"}'
want 409 "an unknown machine"; expect "$last" 'Unknown machine nobody' "an unknown machine"

for r in made/fresh made/repo; do launch stop "{\"root\": \"~/$r\"}"; done
grep 'extension hook\|extension render\|^job' "$work"/*.out && fail "an extension failed"
echo "launcher: ok"
