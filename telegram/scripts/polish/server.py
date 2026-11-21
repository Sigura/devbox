"""/po's model in the Telegram container: burnish's engine (engine.py, selector.py) behind the
chat-completions call the plugin makes, on a Unix socket in the bot's state folder, which every
session's container mounts. The weights load on the first request and unload after the tier's
keep_alive_seconds. Voice messages (TG_VOICE) come to the same socket as the audio file in the
body of POST /v1/audio/transcriptions, and leave as the text Whisper heard."""

import io

import json
import os
import signal
import socketserver
import sys
from http.server import BaseHTTPRequestHandler
from pathlib import Path

from polish.config import load_config
from polish.engine import EngineError, LlamaEngine, WhisperEngine
from polish.log import logger
from polish.models import ModelStore
from polish.selector import ModelSelector, Selection

SOCKET_NAME = "polish.sock"
CONFIG_NAME = "polish.toml"
# Telegram gives a bot files of up to 20 MB.
AUDIO_MAX_BYTES = 25 * 1024 * 1024


def cpu_warning(selection: Selection) -> str | None:
    if selection.on_gpu:
        return None
    if selection.gpus_busy:
        return f"{selection.model} ran on the CPU: no GPU has room for a GPU model (the most free one: {selection.free_vram_mb} MiB)"
    return f"{selection.model} ran on the CPU: the Telegram container sees no GPU"


def make_handler(engine: LlamaEngine | None, selector: ModelSelector, whisper: WhisperEngine | None = None):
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

        def transcribe(self) -> None:
            if whisper is None:
                self._send(503, {"error": {"message": "the engine runs without voice (TG_VOICE)"}})
                return
            length = int(self.headers.get("Content-Length", 0))
            if not 0 < length <= AUDIO_MAX_BYTES:
                self._send(413, {"error": {"message": f"an audio file of 1 to {AUDIO_MAX_BYTES} bytes, got {length}"}})
                return
            selection = selector.voice(whisper.cfg, whisper.vram_mb, whisper.is_pulled)
            warning = cpu_warning(selection)
            try:
                text = whisper.transcribe(selection, io.BytesIO(self.rfile.read(length)))
            except EngineError as e:
                logger.error("{}", e)
                self._send(503, {"error": {"message": f"{e} ({warning})" if warning else str(e)}})
                return
            self._send(200, {"model": selection.model, "warning": warning, "text": text})

        def do_POST(self) -> None:
            if self.path.endswith("/audio/transcriptions"):
                self.transcribe()
                return
            if not self.path.endswith("/chat/completions"):
                self._send(404, {"error": {"message": f"no {self.path} here"}})
                return
            if engine is None:
                self._send(503, {"error": {"message": "the engine has no /po models (TG_POLISH, TG_POLISH_MODELS)"}})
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


def serve(
    engine: LlamaEngine | None, selector: ModelSelector, socket_path: Path, whisper: WhisperEngine | None = None
) -> Server:
    socket_path.unlink(missing_ok=True)
    server = Server(str(socket_path), make_handler(engine, selector, whisper))
    # The sessions run as the same user in their own containers.
    socket_path.chmod(0o600)
    return server


def main() -> int:
    state = Path(os.environ["TELEGRAM_STATE_DIR"])
    cfg = load_config(state / CONFIG_NAME)
    engine = whisper = None
    if cfg.engine.models_dir is not None:
        if cfg.engine.models_dir.is_dir():
            engine = LlamaEngine(cfg.engine, ModelStore(cfg))
        else:
            logger.error("no models folder {} (TG_POLISH_MODELS)", cfg.engine.models_dir)
    if cfg.voice.models_dir is not None:
        whisper = WhisperEngine(cfg.voice)
    engines = [e for e in (engine, whisper) if e is not None]
    if not engines:
        logger.error("neither /po's models (TG_POLISH_MODELS) nor voice's (TG_VOICE_MODELS)")
        return 1
    selector = ModelSelector(
        cfg.selection,
        lambda gpu: sum(e.vram_mb(gpu) for e in engines),
        installed=engine.is_pulled if engine else lambda model: False,
        reserved_mb=cfg.voice.min_free_vram_mb if whisper else 0,
    )
    server = serve(engine, selector, state / SOCKET_NAME, whisper)
    logger.info(
        "serving on {}, /po's models in {} (GPU offload: {}), voice's in {}",
        state / SOCKET_NAME, cfg.engine.models_dir, engine.supports_gpu() if engine else None, cfg.voice.models_dir,
    )
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        server.serve_forever()
    finally:
        for e in engines:
            e.unload()
        (state / SOCKET_NAME).unlink(missing_ok=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
