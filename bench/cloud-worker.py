"""A local cloud Worker for tests: the protocol of ultimate/extensions/cloud.agel
and of the original's Worker. Sealed objects are raw bytes, which an Agel
host's sockets can't carry (they hold text), so this stand-in is Python.

    python3 bench/cloud-worker.py [PORT]     # prints "worker: http://127.0.0.1:PORT"

  Authorization: Bearer cloud-token (else 401)
  PUT/GET /sync/snapshots/<project>/<id>/<name>   objects, kept in memory
  POST /sync/backups/<project>/<id>   {key name machine createdAt bytes uploaded parent force}
      commits a backup; 409 {error latest} when parent is not the latest
  GET /sync/register                  {projects machines}
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

objects = {}
projects = {}


class Worker(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, code, body, kind="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body, separators=(",", ":")).encode()
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length") or 0))

    def authorized(self):
        if self.headers.get("Authorization") == "Bearer cloud-token":
            return True
        self.body()
        self.reply(401, {"error": "unauthorized"})
        return False

    def do_GET(self):
        if not self.authorized():
            return
        if self.path == "/sync/register":
            return self.reply(200, {"projects": list(projects.values()), "machines": []})
        if self.path.startswith("/sync/snapshots/") and self.path in objects:
            return self.reply(200, objects[self.path], "application/octet-stream")
        self.reply(404, {"error": "no such object"})

    def do_PUT(self):
        if not self.authorized():
            return
        data = self.body()
        if not self.path.startswith("/sync/snapshots/"):
            return self.reply(404, {})
        objects[self.path] = data
        self.reply(200, {})

    def do_POST(self):
        if not self.authorized():
            return
        data = self.body()
        if not self.path.startswith("/sync/backups/"):
            return self.reply(404, {})
        project, backup = self.path[len("/sync/backups/"):].split("/")[:2]
        try:
            b = json.loads(data or b"{}")
        except ValueError:
            b = {}
        latest = projects.get(project, {}).get("latest")
        if latest and not b.get("force") and latest["id"] != b.get("parent"):
            return self.reply(409, {"error": f"{latest['machine']} backed up this project after your last backup", "latest": latest})
        new = {"id": backup, "machine": b.get("machine"), "at": b.get("createdAt"), "bytes": b.get("bytes"),
               "uploaded": b.get("uploaded"), "parent": b.get("parent")}
        projects[project] = {"hash": project, "key": b.get("key"), "name": b.get("name"), "latest": new}
        self.reply(200, {"latest": new})


server = ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 0), Worker)
print(f"worker: http://127.0.0.1:{server.server_address[1]}", flush=True)
server.serve_forever()
