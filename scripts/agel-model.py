#!/usr/bin/env python3
"""A model for Agel OS, over plain HTTP on this computer.

Agel OS has no TLS, so it reaches a model through this program, which answers
chat-completions requests with the Claude Code or Codex login of this computer,
or with a model that runs here in Ollama. Any other local server that speaks
the same protocol (LM Studio, llama.cpp) can take its place.

  scripts/agel-model.py [--port 4800] [--with claude|codex|ollama] [--model NAME]
  scripts/agel-model.py --script FILE     replies from a JSON list, for tests:
                                          each is a text, given in order, or
                                          [WORDS, TEXT], given to the first
                                          request whose last part has WORDS

Claude Code runs without tools, settings or MCP servers, and Codex without the
user's configuration, in an empty folder it can only read: they write text.
The server listens on 127.0.0.1; Agel OS reaches it as `gateway`.
"""
import argparse
import json
import subprocess
import sys
import tempfile
import threading
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def claude(model, system, prompt):
    with tempfile.TemporaryDirectory() as empty:
        run = subprocess.run(
            ["claude", "-p", "--output-format", "json", "--model", model or "sonnet", "--tools", "",
             "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence",
             "--system-prompt", system],
            input=prompt, capture_output=True, text=True, cwd=empty, timeout=900,
        )
    try:
        answer = json.loads(run.stdout)
    except ValueError:
        raise RuntimeError((run.stderr or run.stdout or "claude answered nothing")[-500:])
    if answer.get("is_error"):
        raise RuntimeError(str(answer.get("result"))[-500:])
    usage = answer.get("usage", {})
    read = sum(usage.get(k, 0) for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
    return answer["result"], {"prompt_tokens": read, "completion_tokens": usage.get("output_tokens", 0)}


def codex(model, system, prompt):
    with tempfile.TemporaryDirectory() as empty, tempfile.NamedTemporaryFile("r") as answer:
        run = subprocess.run(
            ["codex", "exec", "--ephemeral", "--ignore-user-config", "--skip-git-repo-check",
             "--sandbox", "read-only", "--color", "never", "--output-last-message", answer.name]
            + (["--model", model] if model else []) + ["-"],
            input="Answer as the assistant described below, in text only. Its tools are not yours: "
                  "where it would use one, write the call block it describes and stop.\n\n"
                  "%s\n\n%s" % (system, prompt),
            capture_output=True, text=True, cwd=empty, timeout=900,
        )
        text = answer.read()
    if run.returncode or not text.strip():
        raise RuntimeError((run.stderr or run.stdout or "codex answered nothing")[-500:])
    return text, {"prompt_tokens": len(prompt) // 4, "completion_tokens": len(text) // 4}


def ollama(model, system, prompt):
    request = {
        "model": model or "qwen3:30b-a3b", "stream": False, "think": False,
        # Ollama's own default would cut the system prompt off.
        "options": {"num_ctx": 32768, "temperature": 0.2},
        "messages": [{"role": "system", "content": system}, {"role": "user", "content": prompt + "\n/no_think"}],
    }
    call = urllib.request.Request("http://127.0.0.1:11434/api/chat", json.dumps(request).encode(),
                                  {"Content-Type": "application/json"})
    with urllib.request.urlopen(call, timeout=1800) as answer:
        said = json.load(answer)
    return said["message"]["content"], {"prompt_tokens": said.get("prompt_eval_count", 0),
                                        "completion_tokens": said.get("eval_count", 0)}


def scripted(replies, prompt):
    late = prompt[-1500:]
    for index, reply in enumerate(replies):
        if not isinstance(reply, str) and reply[0] in late:
            return replies.pop(index)[1]
    for index, reply in enumerate(replies):
        if isinstance(reply, str):
            return replies.pop(index)
    return "(the script has nothing more to say)"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=4800)
    parser.add_argument("--with", dest="program", choices=("claude", "codex", "ollama"), default="claude")
    parser.add_argument("--model", help="the program's name for a model; its default without")
    parser.add_argument("--script")
    parser.add_argument("--log", help="append each request and reply to this file")
    arguments = parser.parse_args()
    replies = json.load(open(arguments.script)) if arguments.script else None
    lock = threading.Lock()

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            request = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            said = {"system": "", "user": ""}
            for message in request["messages"]:
                content = message["content"]
                if not isinstance(content, str):
                    content = "".join(part.get("text", "") for part in content)
                said["system" if message["role"] == "system" else "user"] += content
            try:
                if replies is None:
                    text, usage = {"claude": claude, "codex": codex, "ollama": ollama}[arguments.program](arguments.model, said["system"], said["user"])
                else:
                    with lock:
                        text = scripted(replies, said["user"])
                    usage = {"prompt_tokens": len(said["user"]) // 4, "completion_tokens": len(text) // 4}
            except Exception as problem:  # the OS shows it in the conversation
                self.reply(502, "application/json", json.dumps({"error": {"message": str(problem)}}))
                return
            if arguments.log:
                with lock, open(arguments.log, "a") as log:
                    log.write(json.dumps({"request": said, "reply": text}) + "\n")
            chunk = {"choices": [{"index": 0, "delta": {"role": "assistant", "content": text}, "finish_reason": "stop"}]}
            last = {"choices": [], "usage": usage}
            self.reply(200, "text/event-stream",
                       "data: %s\n\ndata: %s\n\ndata: [DONE]\n\n" % (json.dumps(chunk), json.dumps(last)))

        def reply(self, status, kind, body):
            data = body.encode()
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *_):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", arguments.port), Handler)
    print("agel-model: http://127.0.0.1:%d/v1" % server.server_address[1], file=sys.stderr, flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
