#!/bin/sh
# The screenshot and browser tools on a real headless Chromium: the picture
# reaches the model (an image on the result), selector, fullPage, theme and
# path choose what it shows and where it is saved, a page's console errors,
# uncaught errors and failed loads are listed, a recording is a playable
# WebM, and ULTIMATE_CHROMIUM names the browser. Skipped without one.
#
#   sh ultimate/tests/browser.sh
#   AGEL_HOST="seeds/nim/agel host" sh ultimate/tests/browser.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=${AGEL_HOST:-$root/target/release/agel-host}
case "$host" in /*) ;; *) host="$root/$host" ;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/ultimate-browser.XXXXXX")
trap 'st=$?; pkill -f "$work/" 2>/dev/null || true; [ -n "${KEEP:-}" ] || rm -rf "$work" 2>/dev/null || { sleep 3; rm -rf "$work"; } || true; exit $st' EXIT
export HOME="$work/home-dir" PI_CODING_AGENT_DIR="$work/pi"
fail() { cat "$work/out.txt" 2>/dev/null || true; echo "browser: FAIL: $*"; exit 1; }
mkdir -p "$work/project/web" "$work/user" "$HOME"
ask() { # home reply...
  h="$work/$1"; shift
  printf '%s' "$*" | sed "s|PAGE|file://$work/project/web/page.html|g" | python3 -c 'import json,sys; print("(ultimate %s \"Seen.\")" % json.dumps("```call\n" + sys.stdin.read() + "\n```"))' > "$work/script.agel"
  AGEL_HOST="$host" "$root/ultimate/ultimate" run --project "$work/project" --home "$h" --user-dir "$work/user" \
    --script "$work/script.agel" --input "Look." > "$work/out.txt" 2>&1 || fail "the run failed"
}
said() { grep -q -- "$1" "$work/out.txt" || fail "$2: no '$1'"; }
size() { python3 -c 'import struct,sys; print("%dx%d" % struct.unpack(">II", open(sys.argv[1], "rb").read()[16:24]))' "$1"; }

# ULTIMATE_CHROMIUM is asked first
printf '#!/bin/sh\necho "$0" > "%s/ran"\nexit 3\n' "$work" > "$work/not-chrome"; chmod +x "$work/not-chrome"
(export ULTIMATE_CHROMIUM="$work/not-chrome"; ask stub '(screenshot "PAGE")')
[ -e "$work/ran" ] || fail "ULTIMATE_CHROMIUM was not run"
said 'The browser closed before the page was done' "a browser that dies"

chrome=""
for c in "${ULTIMATE_CHROMIUM:-}" /usr/bin/chromium /usr/bin/google-chrome-stable /usr/bin/google-chrome "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"; do [ -n "$c" ] && [ -x "$c" ] && chrome=$c && break; done
[ -n "$chrome" ] || { echo "browser: ok (no Chromium here; only the lookup was tested)"; exit 0; }
cat > "$work/project/web/page.html" <<'EOF'
<!doctype html><title>A test page</title>
<style>body{margin:0;background:#fff}@media (prefers-color-scheme:dark){body{background:#000}}
#box{position:absolute;top:1200px;left:40px;width:200px;height:100px;background:#c00}#tall{height:2400px}</style>
<div id="tall"></div><div id="box"></div>
<img src="missing.png" style="position:absolute;top:400px;left:200px">
<script>console.error('from the page'); setTimeout(() => { throw new Error('uncaught here'); }, 10);
let x = 0; setInterval(() => { document.getElementById('box').style.left = (x = (x + 5) % 150) + 'px'; document.getElementById('box').style.top = '20px'; }, 40);</script>
EOF
ask shots '(screenshot "PAGE" path "shots/a.png")
(screenshot "PAGE" width 375 height 700 fullPage #t path "full.png")
(screenshot "PAGE" selector "#box" theme dark path "box.png")
(screenshot "PAGE" selector "#nowhere" timeoutMs 1500)
(screenshot "PAGE" colour "red")
(screenshot "PAGE" path "shot.jpg")'
said 'Title: A test page' "the title"
said "PNG: $work/project/shots/a.png" "the path"
said 'Console error: from the page' "a console error"
said 'Page error: Error: uncaught here' "an uncaught error"
said 'Console error: Failed to load resource.*missing.png' "a failed load"
[ "$(size "$work/project/shots/a.png")" = 1440x900 ] || fail "the default size is $(size "$work/project/shots/a.png")"
[ "$(size "$work/project/full.png")" = 375x2400 ] || fail "the full page is $(size "$work/project/full.png")"
[ "$(size "$work/project/box.png")" = 200x100 ] || fail "the element is $(size "$work/project/box.png")"
grep -q 'tool "[^"]*" "screenshot" "[^"]*" #f ("[0-9a-f]*-1440x900.png")' "$work/shots/journal.agel" || fail "the picture is not on the result"
said 'original 375x2400, displayed at 250x1600' "a tall page is shrunk for the model"
said 'nothing matches #nowhere after 1500 ms' "a selector that matches nothing"
said 'unknown option colour; the options are width, height, selector' "an unknown option"
said 'path is where the PNG is saved and must end in .png' "a path that is no PNG"
# the theme: the corner of a dark page is black
ask dark '(screenshot "PAGE" theme dark path "dark.png")
(screenshot "PAGE" theme light path "light.png")'
corner() { python3 - "$1" <<'EOF'
import struct, sys, zlib
d = open(sys.argv[1], "rb").read(); i = 8; raw = b""
while i < len(d):
    n, t = struct.unpack(">I4s", d[i:i + 8])
    if t == b"IDAT": raw += d[i + 8:i + 8 + n]
    i += 12 + n
print("dark" if zlib.decompress(raw)[1] < 64 else "light")
EOF
}
[ "$(corner "$work/project/dark.png")" = dark ] || fail "theme dark is $(corner "$work/project/dark.png")"
[ "$(corner "$work/project/light.png")" = light ] || fail "theme light is $(corner "$work/project/light.png")"

# a recording, on a slowed CPU
if command -v ffmpeg > /dev/null && command -v ffprobe > /dev/null; then
  ask record '(browser "PAGE" ("record") ("slow" 2) ("viewport" 640 480) ("eval" "new Promise((r) => setTimeout(() => r(7), 1500))"))'
  said 'Step 1: ✓ eval → 7' "the step"
  clip=$(sed -n 's/^Video: //p' "$work/out.txt" | head -1)
  case "$clip" in "$work/record/recordings/"*.webm) ;; *) fail "no recording ($clip)" ;; esac
  ffprobe -v error -show_entries stream=codec_name,width,height -show_entries format=duration -of csv=p=0 "$clip" > "$work/probe"
  grep -q '^vp8,640,480' "$work/probe" || fail "the clip is $(cat "$work/probe")"
  python3 -c 'import sys; d = float(open(sys.argv[1]).read().split()[-1]); sys.exit(0 if 1 < d < 60 else "duration %s" % d)' "$work/probe" || fail "the clip's length"
  [ "$(ls "$work/record/recordings" | wc -l | tr -d ' ')" = 1 ] || fail "frames were left behind"
fi
echo "browser: ok"
