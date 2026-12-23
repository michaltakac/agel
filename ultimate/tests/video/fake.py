#!/usr/bin/env python3
"""ChatGPT's file upload, video connector and Codex responses, and OpenAI's
Files and Responses APIs, for tests/video.sh.   fake.py LOG
Every request is a line of LOG: method, path and what matters of the body.
A question holding "stall" makes the frame reads hang."""
import json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

log = open(sys.argv[1], "a")
REASONING = {"type": "reasoning", "id": "rs_1", "summary": [], "encrypted_content": "sealed", "weight": 1.50}
state = {"stall": False}


def note(*a):
    print(*a, file=log, flush=True)


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length", 0)))

    def answer(self, data, kind="application/json", status=200, headers=()):
        data = data if isinstance(data, bytes) else (data if isinstance(data, str) else json.dumps(data)).encode()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        try:
            self.wfile.write(data)
        except BrokenPipeError:
            pass

    def do_PUT(self):
        note("PUT", self.path, self.headers.get("x-ms-blob-type"), len(self.body()))
        self.answer("", status=201)

    def do_DELETE(self):
        note("DELETE", self.path)
        self.answer({"deleted": True})

    def do_POST(self):
        raw = self.body()
        path = self.path
        if path == "/chatgpt/files":
            m = json.loads(raw)
            note("files", m["file_name"], m["file_size"], m["use_case"], self.headers["chatgpt-account-id"], self.headers["authorization"])
            return self.answer({"file_id": "file_1", "upload_url": "http://127.0.0.1:%d/blob" % self.server.server_port})
        if path == "/chatgpt/files/file_1/uploaded":
            return self.answer({"status": "success"})
        if path == "/chatgpt/ps/mcp":
            m = json.loads(raw)
            if m["method"] == "initialize":
                return self.answer("event: message\ndata: %s\n\n" % json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"protocolVersion": "2025-06-18"}}), "text/event-stream", headers=[("mcp-session-id", "sess-1")])
            assert self.headers["mcp-session-id"] == "sess-1"
            if m["method"] != "tools/call":
                return self.answer("", status=202)
            a = m["params"]["arguments"]
            note("view", json.dumps(a, sort_keys=True))
            if a["modalities"] == []:
                content = [{"type": "text", "text": '{"duration": 3.0, "has_audio": true}'}]
            else:
                if state["stall"]:
                    time.sleep(20)
                meta = {} if a.get("cursor") else {"next_cursor": "more"}
                content = [{"type": "text", "text": json.dumps(meta)}, {"type": "text", "text": "t=0.5"}, {"type": "image", "mimeType": "image/jpeg", "data": "RlJBTUU="}]
                if "audio" in a["modalities"] and not a.get("cursor"):
                    content.append({"type": "audio", "mimeType": "audio/wav", "data": "U09VTkQ="})
            return self.answer({"jsonrpc": "2.0", "id": m["id"], "result": {"content": content}})
        if path == "/chatgpt/codex/responses":
            m = json.loads(raw)
            state["stall"] = "stall" in json.dumps(m["input"][0])
            outputs = [i for i in m["input"] if i["type"] == "function_call_output"]
            note("respond", m["model"], m["reasoning"]["effort"], "look" if "quick first look" in m["instructions"] else "full", "tools", len(m["tools"]))
            usage = {"input_tokens": 1000, "output_tokens": 50}
            if not outputs:
                note("question", m["input"][0]["content"][0]["text"].replace("\n", "|"))
                call = {"type": "function_call", "name": "video_view", "call_id": "call_1", "arguments": '{"start": 0, "end": 9.5, "fps": 1.5, "resolution": 240, "audio": true}'}
                items, text = [REASONING, call], ""
            else:
                assert m["input"][1] == REASONING, m["input"][1]
                parts = [p["type"] for p in outputs[0]["output"]]
                note("got", " ".join(parts))
                items, text = [{"type": "message"}], "It flickers at 1.2 s."
            events = [{"type": "response.output_item.done", "item": i} for i in items]
            if text:
                events.append({"type": "response.output_text.delta", "delta": text})
            events.append({"type": "response.completed", "response": {"output": items, "usage": usage}})
            return self.answer("".join("data: %s\n\n" % json.dumps(e) for e in events), "text/event-stream",
                               headers=[("x-codex-primary-window-minutes", "300"), ("x-codex-secondary-window-minutes", "10080"), ("x-codex-secondary-used-percent", "37")])
        if path == "/v1/files":
            note("api-upload", self.headers["authorization"], b'name="purpose"' in raw, b"user_data" in raw, b"video/webm" in raw)
            return self.answer({"id": "file_9"})
        if path == "/v1/responses":
            m = json.loads(raw)
            note("api-ask", m["model"], m["tools"][0]["type"], m["input"][0]["content"][0]["file_id"])
            return self.answer({"output": [{"type": "video_read_call", "start_seconds": 0, "end_seconds": 2.5, "frames": {"fps": 1}},
                                           {"type": "message", "content": [{"text": "A red square."}]}], "usage": {"input_tokens": 10000, "output_tokens": 100}})
        self.answer({"error": "unknown " + path}, status=404)


s = ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_port, flush=True)
s.serve_forever()
