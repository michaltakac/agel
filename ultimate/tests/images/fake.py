#!/usr/bin/env python3
"""Every model API the providers speak, on one local port, for images.sh.
Each request body is kept as DIR/<name>-<n>.json, where <name> is the first
path segment (the base URL names the provider). A request whose transcript
has no tool result yet is answered with a call that reads pic.png, any
other with "Done.".   fake.py DIR"""
import json, os, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

out = sys.argv[1]
counts = {}


def sse(events):
    return "".join("data: %s\n\n" % (e if isinstance(e, str) else json.dumps(e)) for e in events)


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        name = self.path.split("/")[1]
        counts[name] = counts.get(name, 0) + 1
        with open(os.path.join(out, "%s-%d.json" % (name, counts[name])), "w") as f:
            f.write(raw)
        with open(os.path.join(out, "%s-%d.headers" % (name, counts[name])), "w") as f:
            f.write(str(self.headers))
        text = "Done." if "[result " in raw else 'Reading it.\n```call\n(read "pic.png")\n```'
        path, kind = self.path, "text/event-stream"
        if path.endswith("/messages"):
            body = sse([{"type": "message_start", "message": {"usage": {"input_tokens": 5, "output_tokens": 1}}},
                        {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": text}},
                        {"type": "message_delta", "delta": {"stop_reason": "end_turn"}, "usage": {"output_tokens": 3}}])
        elif path.endswith("/chat/completions"):
            body = sse([{"choices": [{"delta": {"content": text}}]},
                        {"choices": [{"delta": {}}], "usage": {"prompt_tokens": 5, "completion_tokens": 3}}, "[DONE]"])
        elif path.endswith("/responses"):
            body = sse([{"type": "response.output_text.delta", "delta": text},
                        {"type": "response.completed", "response": {"usage": {"input_tokens": 5, "output_tokens": 3}}}])
        elif path.endswith("/converse"):
            kind = "application/json"
            body = json.dumps({"output": {"message": {"content": [{"text": text}]}}, "usage": {"inputTokens": 5, "outputTokens": 3}})
        else:
            body = sse([{"candidates": [{"content": {"parts": [{"text": text}]}}], "usageMetadata": {"promptTokenCount": 5, "candidatesTokenCount": 3}}])
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


s = ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_port, flush=True)
s.serve_forever()
