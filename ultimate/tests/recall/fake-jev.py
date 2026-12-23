# A local stand-in for TypeSafe's Jev: a choice answers "evening-note" with
# probability 0.62 and logs what it was asked.
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer


class Jev(BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        with open(sys.argv[1], "a") as log:
            log.write(json.dumps(body) + "\n")
        answers = {}
        for name, q in body["questions"].items():
            options = list(q["criteria"])
            p = {o: 0.01 for o in options}
            p["evening-note" if "evening-note" in p else options[0]] = 0.62
            answers[name] = {"type": "choice", "choice": max(p, key=p.get), "confidence": 0.62, "probabilities": p}
        out = json.dumps({"model": body["model"], "answers": answers, "usage": {}}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def log_message(self, *a):
        pass


server = HTTPServer(("127.0.0.1", 0), Jev)
print(server.server_port, flush=True)
server.serve_forever()
