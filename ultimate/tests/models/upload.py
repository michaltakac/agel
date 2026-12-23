#!/usr/bin/env python3
"""upload.py URL HOME: sends a 9 MB video in 4 MB pieces, as the composer
does, and checks the refusals: a piece out of order, a file that is too
large for its kind, more bytes than announced, and a cancelled upload."""
import base64, json, os, sys, urllib.error, urllib.request

url, home = sys.argv[1:3]
MB = 1024 * 1024


def post(path, body):
    r = urllib.request.Request(url + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=300) as a:
            t = a.read()
            return a.status, json.loads(t) if t else {}
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def left():
    d = os.path.join(home, "attachments")
    return [os.path.join(p, f) for p, _, fs in os.walk(d) for f in fs]


def piece(data, offset, size, name="clip.mp4", id=None):
    return post("/api/attach-part", {"name": name, "type": "video/mp4", "size": size, "offset": offset, "data": base64.b64encode(data).decode(), **({"id": id} if id else {})})


clip = os.urandom(9 * MB)
status, a = piece(clip[:4 * MB], 0, len(clip))
assert status == 200 and a["received"] == 4 * MB and "path" not in a, a
status, bad = piece(clip[8 * MB:], 8 * MB, len(clip), id=a["id"])
assert status == 400 and "Expected the piece at %d" % (4 * MB) in bad["error"], bad
piece(clip[4 * MB:8 * MB], 4 * MB, len(clip), id=a["id"])
status, done = piece(clip[8 * MB:], 8 * MB, len(clip), id=a["id"])
assert status == 200 and open(done["path"], "rb").read() == clip, "the pieces do not make the file"
assert done["line"] == "Attached file: `clip.mp4` (9.4 MB, video/mp4) at `%s`" % done["path"], done["line"]
status, no = piece(b"x", 0, 257 * MB)
assert status == 413 and "Videos up to 256 MB" in no["error"], no
status, no = piece(b"x", 0, 9 * MB, name="notes.zip")
assert status == 413 and "Files up to 8 MB" in no["error"], no
before = left()
status, a = piece(b"x" * 10, 0, 100)
assert len(left()) == len(before) + 1
post("/api/attach-cancel", {"id": a["id"]})
assert left() == before, "a cancelled upload was left behind"
status, a = piece(b"x" * 10, 0, 20)
status, no = piece(b"x" * 30, 10, 20, id=a["id"])
assert status == 400 and left() == before, "more bytes than announced were kept"
