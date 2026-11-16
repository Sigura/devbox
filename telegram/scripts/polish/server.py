"""/po's model in the Telegram container: burnish's engine (engine.py, selector.py) behind the
chat-completions call the plugin makes, on a Unix socket in the bot's state folder, which every
session's container mounts. The weights load on the first request and unload after the tier's
keep_alive_seconds."""

import json
import os
import signal
import socketserver
import sys
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from polish.config import load_config
from polish.engine import EngineError, LlamaEngine
from polish.log import logger
from polish.models import ModelStore
from polish.selector import ModelSelector, Selection

SOCKET_NAME = "polish.sock"
CONFIG_NAME = "polish.toml"


def cpu_warning(selection: Selection) -> str | None:
    if selection.on_gpu:
        return None
    if selection.gpus_busy:
        return f"{selection.model} ran on the CPU: no GPU has room for a GPU model (the most free one: {selection.free_vram_mb} MiB)"
    return f"{selection.model} ran on the CPU: the Telegram container sees no GPU"


def make_handler(engine: LlamaEngine, selector: ModelSelector):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args) -> None:
            pass

        def _send(self, status: int, body: dict) -> None:
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self) -> None:
            self._send(200, {"status": "ok"})

        def do_POST(self) -> None:
            if not self.path.endswith("/chat/completions"):
                self._send(404, {"error": {"message": f"no {self.path} here"}})
                return
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                by_role = {m["role"]: m["content"] for m in body["messages"]}
                system, user, max_tokens = by_role.get("system", ""), by_role["user"], int(body["max_tokens"])
            except (ValueError, KeyError, TypeError) as e:
                self._send(400, {"error": {"message": f"bad request: {e!r}"}})
                return
            selection = selector.select(body.get("model") or None)
            warning = cpu_warning(selection)
            try:
                reply = engine.chat(selection, system, user, max_tokens)
            except EngineError as e:
                selector.invalidate()
                logger.error("{}", e)
                self._send(503, {"error": {"message": f"{e} ({warning})" if warning else str(e)}})
                return
            self._send(200, {
                "model": selection.model,
                "warning": warning,
                "choices": [{
                    "index": 0,
                    "message": {"role": "assistant", "content": reply.text},
                    "finish_reason": "length" if reply.truncated else "stop",
                }],
            })

    return Handler


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True


def serve(engine: LlamaEngine, selector: ModelSelector, socket_path: Path) -> Server:
    socket_path.unlink(missing_ok=True)
    server = Server(str(socket_path), make_handler(engine, selector))
    # The sessions run as the same user in their own containers.
    socket_path.chmod(0o600)
    return server


def main() -> int:
    state = Path(os.environ["TELEGRAM_STATE_DIR"])
    cfg = load_config(state / CONFIG_NAME)
    if not cfg.engine.models_dir.is_dir():
        logger.error("no models folder {} (TG_POLISH_MODELS)", cfg.engine.models_dir)
        return 1
    engine = LlamaEngine(cfg.engine, ModelStore(cfg))
    selector = ModelSelector(cfg.selection, engine.vram_mb)
    server = serve(engine, selector, state / SOCKET_NAME)
    logger.info("serving on {}, models in {}, GPU offload: {}", state / SOCKET_NAME, cfg.engine.models_dir, engine.supports_gpu())
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        server.serve_forever()
    finally:
        engine.unload()
        (state / SOCKET_NAME).unlink(missing_ok=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
