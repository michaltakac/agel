#!/usr/bin/env python3
"""Asserts what a captured request carries: check.py FILE API IMAGE...
API names the shape of an image block; every IMAGE file must be there, in
order, byte for byte, and no marker line may be left in the text. With no
IMAGE there must be no image block."""
import base64, json, sys

path, api, images = sys.argv[1], sys.argv[2], sys.argv[3:]
got, texts = [], []


def walk(x):
    if isinstance(x, list):
        for y in x:
            walk(y)
    elif isinstance(x, dict):
        if api == "anthropic" and x.get("type") == "image" and "source" in x:
            assert x["source"]["type"] == "base64"
            got.append((x["source"]["media_type"], x["source"]["data"]))
        elif api == "chat" and x.get("type") == "image_url":
            head, data = x["image_url"]["url"].split(";base64,")
            got.append((head[5:], data))
        elif api == "responses" and x.get("type") == "input_image":
            head, data = x["image_url"].split(";base64,")
            got.append((head[5:], data))
        elif api == "gemini" and "inlineData" in x:
            got.append((x["inlineData"]["mimeType"], x["inlineData"]["data"]))
        elif api == "bedrock" and "image" in x:
            got.append(("image/" + x["image"]["format"], x["image"]["source"]["bytes"]))
        elif api == "mcp" and x.get("type") == "image" and "data" in x:
            got.append((x["mimeType"], x["data"]))
        else:
            if isinstance(x.get("text"), str):
                texts.append(x["text"])
            for y in x.values():
                walk(y)


for line in open(path, encoding="utf-8"):
    if line.strip():
        walk(json.loads(line))
want = [open(f, "rb").read() for f in images]
have = [base64.b64decode(d) for _, d in got]
if have != want:
    sys.exit("%s: %d image blocks, wanted %d%s" % (path, len(have), len(want), "" if len(have) != len(want) else " (the bytes differ)"))
for (kind, _), data in zip(got, have):
    if kind != ("image/png" if data[:4] == b"\x89PNG" else "image/jpeg"):
        sys.exit("%s: media type %s for %r" % (path, kind, data[:4]))
if images and any("[image: " in t for t in texts):
    sys.exit("%s: a marker line was left in the text" % path)
