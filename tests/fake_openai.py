#!/usr/bin/env python3
"""A scripted OpenAI-compatible chat server for tests: fake_openai.py PORT SCRIPT LOG.

SCRIPT is a JSON list of replies, served in order to /chat/completions (streamed when asked):
{"text": "..."} or {"tool": NAME, "args": {...}}. Past the end, every reply is {"text": "done"}.
Each request's messages go to LOG as one JSON line, so a test sees what reached the model.
Requests whose system prompt is OpenCode's title generator get a fixed title and don't use the script.
"""
import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

port, script_path, log_path = int(sys.argv[1]), sys.argv[2], sys.argv[3]
with open(script_path) as f:
    script = json.load(f)
lock = threading.Lock()
served = 0


def is_title(messages):
    first = messages[0].get("content") if messages else ""
    text = first if isinstance(first, str) else json.dumps(first)
    return "title" in text.lower()[:400] and "generate" in text.lower()[:400]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        body = json.dumps({"data": [{"id": "fake", "object": "model"}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        global served
        req = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        messages = req.get("messages", [])
        if is_title(messages):
            reply = {"text": "Test session"}
        else:
            with lock:
                reply = script[served] if served < len(script) else {"text": "done"}
                served += 1
                with open(log_path, "a") as f:
                    f.write(json.dumps({"n": served, "model": req.get("model"), "messages": messages,
                                        "tools": [t["function"]["name"] for t in req.get("tools", [])]}) + "\n")
        if "tool" in reply:
            delta = {"role": "assistant", "tool_calls": [{"index": 0, "id": f"call_{served}", "type": "function",
                     "function": {"name": reply["tool"], "arguments": json.dumps(reply["args"])}}]}
            finish = "tool_calls"
        else:
            delta = {"role": "assistant", "content": reply["text"]}
            finish = "stop"
        base = {"id": f"c{served}", "object": "chat.completion.chunk", "created": 0, "model": req.get("model", "fake")}
        usage = {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}
        if req.get("stream"):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for chunk in ({**base, "choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
                          {**base, "choices": [{"index": 0, "delta": {}, "finish_reason": finish}], "usage": usage}):
                self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
            self.wfile.write(b"data: [DONE]\n\n")
        else:
            msg = {k: v for k, v in delta.items()}
            body = json.dumps({**base, "object": "chat.completion",
                               "choices": [{"index": 0, "message": msg, "finish_reason": finish}], "usage": usage})
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(body.encode())


ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
