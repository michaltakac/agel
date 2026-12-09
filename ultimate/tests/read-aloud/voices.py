# A stand-in for OpenAI's audio/speech and Gemini's generateContent: it
# checks the key and the request and answers fixed PCM.
import base64, json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        if self.path == "/v1/audio/speech":
            if self.headers.get("authorization") != "Bearer sk-test" or body.get("response_format") != "pcm":
                self.send_response(401); self.end_headers(); self.wfile.write(b'{"error":"bad key"}'); return
            self.send_response(200); self.end_headers(); self.wfile.write(("OPENAI:" + body["voice"] + ":" + body["input"]).encode())
        elif self.path.endswith(":generateContent"):
            if self.headers.get("x-goog-api-key") != "g-test":
                self.send_response(403); self.end_headers(); self.wfile.write(b'{"error":{"message":"bad key"}}'); return
            voice = body["generationConfig"]["speechConfig"]["voiceConfig"]["prebuiltVoiceConfig"]["voiceName"]
            data = base64.b64encode(("GEMINI:" + voice + ":" + body["contents"][0]["parts"][0]["text"]).encode()).decode()
            out = {"candidates": [{"content": {"parts": [{"inlineData": {"mimeType": "audio/L16;rate=24000", "data": data}}]}}]}
            self.send_response(200); self.end_headers(); self.wfile.write(json.dumps(out).encode())
        else:
            self.send_response(404); self.end_headers()

s = HTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
