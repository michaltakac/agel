#!/usr/bin/env python3
"""same-prefix.py SOURCE THREAD: the thread's request has the source's
instructions and cache key, and its input starts with the source's."""
import json, sys

a, b = (json.load(open(p, encoding="utf-8")) for p in sys.argv[1:3])
text = lambda r: r["input"][0]["content"][0]["text"]
mine = text(a)
tail = "\n[assistant]\n"
assert mine.endswith(tail), mine[-80:]
for key in ("instructions", "prompt_cache_key", "model"):
    if a[key] != b[key]:
        sys.exit("%s differs" % key)
if not text(b).startswith(mine):
    sys.exit("the input differs before byte %d of %d" % (next((i for i, (x, y) in enumerate(zip(mine, text(b))) if x != y), -1), len(mine)))
if "You are now a thread of #2" not in text(b)[len(mine):]:
    sys.exit("no thread note after the history")
