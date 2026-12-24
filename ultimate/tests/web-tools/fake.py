#!/usr/bin/env python3
"""The Parallel API and TypeSafe's systemone, for tests/web-tools.sh.
fake.py LOG: each request is a JSON line of LOG. Keys "good" and "ts-good"
work; "ts-poor" is out of credits."""
import json, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

log = open(sys.argv[1], "a")


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def answer(self, value, status=200):
        data = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.answer({"plain": "yes"})

    def do_POST(self):
        m = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        print(json.dumps({"path": self.path, "body": m}, sort_keys=True), file=log, flush=True)
        if self.path == "/systemone":
            key = self.headers["authorization"][7:]
            if key == "ts-poor":
                return self.answer({"error": "no credits"}, 402)
            return self.answer({"model": m["model"], "answers": {k: {"type": "noul", "noul": 0.8} for k in m["questions"]}, "usage": {"input_tokens": 1000}})
        key = self.headers["x-api-key"]
        if key != "good":
            return self.answer({"error": {"message": "bad key " + key, "ref_id": "r1"}}, 401)
        if self.path == "/search":
            if m["objective"] == "limited":
                return self.answer({"error": {"message": "slow down"}}, 429)
            if m["objective"] == "broken":
                return self.answer({"error": {"message": "it broke on good", "ref_id": "r2"}}, 500)
            return self.answer({"search_id": "s", "session_id": "x", "warnings": [{"type": "w", "message": "Partly stale."}], "results": [
                {"url": "https://docs.example.com/a", "title": "Agel. A language", "publish_date": "2026-05-01", "excerpts": ["First excerpt.", "Second."]},
                {"url": "https://blog.example.org/b", "title": None, "excerpts": ["Another."]}]})
        self.answer({"extract_id": "e", "session_id": "x", "results": [{"url": m["urls"][0], "title": "A page", "excerpts": ["part"], "full_content": "The **whole** page."}],
                     "errors": [{"url": u, "error_type": "not_found", "http_status_code": 404} for u in m["urls"][1:]]})


s = ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_port, flush=True)
s.serve_forever()
