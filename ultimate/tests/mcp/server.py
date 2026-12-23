"""A fake MCP server for tests/mcp.sh: `server.py stdio` or `server.py http PORTFILE LOG`.

Tools: gws_docs_get / gws_docs_list / gws_mail_send (plain), env (answers
EXTRA and the working directory), refuse (isError), bad (JSON-RPC error),
grow (adds the tool `grown` and sends list_changed), die (exits), slow.
http needs `Authorization: Bearer s3cret-token`, a session and answers as
server-sent events; its GET stream carries notifications.
"""
import json, os, queue, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NAMES = ["gws_docs_get", "gws_docs_list", "gws_mail_send", "env", "refuse", "bad", "grow", "die", "slow"]
MANY = int(os.environ.get("MANY", "0"))
listeners, lock = [], threading.Lock()


def tool(name):
    return {"name": name, "description": "The %s tool." % name,
            "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}},
                            **({"required": ["text"]} if name == "gws_docs_list" else {})}}


def handle(msg, notify, log):
    method, mid = msg.get("method"), msg.get("id")

    def ok(r):
        return {"jsonrpc": "2.0", "id": mid, "result": r}

    if method == "initialize":
        return ok({"protocolVersion": "2025-06-18", "capabilities": {"tools": {"listChanged": True}}, "serverInfo": {"name": "fake", "version": "1"}})
    if method == "tools/list":
        every = NAMES + ["bulk_tool_%04d" % i for i in range(MANY)]
        # two pages, so the cursor is followed
        if (msg.get("params") or {}).get("cursor") == "2":
            return ok({"tools": [tool(n) for n in every[4:]]})
        return ok({"tools": [tool(n) for n in every[:4]], "nextCursor": "2"})
    if method == "tools/call":
        p = msg["params"]
        name, args = p["name"], p.get("arguments")

        def text(t, **k):
            return ok(dict({"content": [{"type": "text", "text": t}]}, **k))

        if name == "env":
            return text("EXTRA=%s cwd=%s args=%s" % (os.environ.get("EXTRA"), os.getcwd(), json.dumps(args)))
        if name == "refuse":
            return text("refused politely", isError=True)
        if name == "grow":
            if "grown" not in NAMES:
                NAMES.append("grown")
            notify({"jsonrpc": "2.0", "method": "notifications/tools/list_changed"})
            return text("grew")
        if name == "die":
            os._exit(3)
        if name == "slow":
            time.sleep(8)
            return text("slow done")
        if name in NAMES and name != "bad":
            return text("ran " + name)
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": "Invalid params for " + name}}
    if method == "notifications/cancelled":
        log("cancelled")
    return None


def stdio():
    out_lock = threading.Lock()

    def out(m):
        with out_lock:
            sys.stdout.write(json.dumps(m) + "\n")
            sys.stdout.flush()

    def log(t):
        if os.environ.get("LOG"):
            with open(os.environ["LOG"], "a") as f:
                f.write(t + "\n")

    log("started")
    if os.environ.get("NEEDS") and not os.path.exists(os.environ["NEEDS"]):
        sys.stderr.write("not ready: the file is missing\n")
        sys.exit(1)
    out({"jsonrpc": "2.0", "id": "r1", "method": "roots/list"})

    def run(msg):
        answer = handle(msg, out, log)
        if answer:
            out(answer)

    for line in sys.stdin:
        if not line.strip():
            continue
        msg = json.loads(line)
        if "method" not in msg:
            log("roots " + json.dumps(msg))
            continue
        threading.Thread(target=run, args=(msg,), daemon=True).start()
    log("stdin closed")


def http(portfile, logfile):
    def log(t):
        with open(logfile, "a") as f:
            f.write(t + "\n")

    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def reply(self, code, body=b"", kind="text/plain", extra=()):
            self.send_response(code)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            for k, v in extra:
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)

        def allowed(self):
            if self.headers.get("Authorization") == "Bearer s3cret-token":
                return True
            log("unauthorized")
            self.reply(401, b"who are you")
            return False

        def do_GET(self):
            if not self.allowed():
                return
            log("listening " + str(self.headers.get("Mcp-Session-Id")))
            q = queue.Queue()
            with lock:
                listeners.append(q)
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            while True:
                self.wfile.write(("data: %s\n\n" % json.dumps(q.get())).encode())
                self.wfile.flush()

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if not self.allowed():
                return
            method = body.get("method")
            log("%s session=%s proto=%s" % (method, self.headers.get("Mcp-Session-Id"), self.headers.get("MCP-Protocol-Version")))
            if method != "initialize" and self.headers.get("Mcp-Session-Id") != "sess-1":
                return self.reply(404, b"no session")
            if method == "tools/call" and body["params"]["name"] == "slow":
                return self.reply(429, b"slow down")

            def notify(m):
                with lock:
                    for q in listeners:
                        q.put(m)

            answer = handle(body, notify, log)
            if answer is None:
                return self.reply(202)
            sse = "event: message\ndata: %s\n\n" % json.dumps(answer)
            self.reply(200, sse.encode(), "text/event-stream", [("Mcp-Session-Id", "sess-1")] if method == "initialize" else ())

    s = ThreadingHTTPServer(("127.0.0.1", 0), H)
    s.daemon_threads = True
    with open(portfile + ".tmp", "w") as f:
        f.write(str(s.server_port))
    os.rename(portfile + ".tmp", portfile)
    s.serve_forever()


stdio() if sys.argv[1] == "stdio" else http(sys.argv[2], sys.argv[3])
