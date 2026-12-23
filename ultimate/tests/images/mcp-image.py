#!/usr/bin/env python3
"""A stdio MCP server whose one tool, look, answers a text and an image."""
import base64, json, sys

data = base64.b64encode(open(sys.argv[1], "rb").read()).decode()
for line in sys.stdin:
    m = json.loads(line)
    r = {"initialize": {"protocolVersion": "2025-06-18", "capabilities": {}, "serverInfo": {"name": "eye", "version": "1"}},
         "tools/list": {"tools": [{"name": "look", "inputSchema": {"type": "object"}}]},
         "tools/call": {"content": [{"type": "text", "text": "Here it is."}, {"type": "image", "mimeType": "image/png", "data": data}]}}.get(m.get("method"))
    if r and "id" in m:
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
