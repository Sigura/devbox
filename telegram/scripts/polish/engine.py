import gc
import threading
from dataclasses import dataclass
from typing import Any, BinaryIO, Callable

from polish.log import logger

from polish.config import EngineConfig, VoiceConfig
from polish.models import ModelError, ModelStore
from polish.selector import Selection, query_gpu_free_mb


class EngineError(RuntimeError):
    pass


@dataclass(frozen=True)
class Reply:
    text: str
    truncated: bool


def _create_llama(**kwargs) -> Any:
    from llama_cpp import Llama

    llama = Llama(**kwargs)
    formatter = no_think_formatter(llama)
    if formatter is not None:
        llama.chat_handler = formatter.to_chat_handler()
    return llama


def no_think_formatter(llama: Any) -> Any:
    # Qwen3.8's template opens <think> unless enable_thinking=False and ignores /no_think.
    # create_chat_completion can't pass template variables, so the default handler is replaced.
    template = llama.metadata.get("tokenizer.chat_template", "")
    if "enable_thinking" not in template:
        return None
    from llama_cpp.llama_chat_format import Jinja2ChatFormatter

    class NoThinkFormatter(Jinja2ChatFormatter):
        def __call__(self, **kwargs):
            return super().__call__(enable_thinking=False, **kwargs)

    def text(token: int) -> str:
        return llama.detokenize([token], special=True).decode("utf-8", "replace") if token != -1 else ""

    eos = llama.token_eos()
    return NoThinkFormatter(template=template, eos_token=text(eos), bos_token=text(llama.token_bos()), stop_token_ids=[eos])


def supports_gpu_offload() -> bool:
    from llama_cpp import llama_supports_gpu_offload

    return bool(llama_supports_gpu_offload())


class _Engine:
    """One model in memory at a time: loaded on the first request, freed by a timer after it idled."""

    def __init__(self, timer_factory: Callable[..., Any], gpu_free_mb: Callable[[int], int | None]):
        self.timer_factory = timer_factory
        self.gpu_free_mb = gpu_free_mb
        # llama.cpp contexts aren't thread-safe, and the server handles requests on a thread pool.
        self._lock = threading.RLock()
        self._model: Any = None
        self._key: tuple | None = None
        self._timer: Any = None
        self._vram: tuple[int, int] | None = None

    def vram_mb(self, gpu: int) -> int:
        loaded = self._vram
        return loaded[1] if loaded and loaded[0] == gpu else 0

    def _ensure_loaded(self, selection: Selection) -> Any:
        key = (selection.model, selection.gpu, tuple(sorted(selection.options.items())))
        if key == self._key:
            return self._model
        self.unload()
        logger.info("loading {} on GPU {} with {}", selection.model, selection.gpu, selection.options)
        # nvidia-smi's PIDs don't match ours inside a container, so our VRAM is measured as the drop in free memory.
        before = self.gpu_free_mb(selection.gpu) if selection.gpu is not None else None
        try:
            self._model = self._load(selection)
        except EngineError:
            raise
        except (ValueError, RuntimeError, OSError, ImportError) as e:
            raise EngineError(f"Could not load {selection.model}: {e}") from e
        self._key = key
        if selection.gpu is not None:
            after = self.gpu_free_mb(selection.gpu)
            if before is None or after is None:
                logger.warning("could not measure the VRAM {} uses on GPU {}", selection.model, selection.gpu)
            else:
                self._vram = (selection.gpu, max(0, before - after))
                logger.info("{} uses {} MiB on GPU {}", selection.model, self._vram[1], selection.gpu)
        return self._model

    def _cancel_timer(self) -> None:
        if self._timer is not None:
            self._timer.cancel()
            self._timer = None

    def _start_timer(self, seconds: float) -> None:
        self._timer = self.timer_factory(seconds, self.unload)
        self._timer.daemon = True
        self._timer.start()

    def unload(self) -> None:
        with self._lock:
            self._cancel_timer()
            if self._model is None:
                return
            logger.info("unloading {}", self._key[0])
            self._close(self._model)
            self._model = None
            self._key = None
            self._vram = None
            gc.collect()


class LlamaEngine(_Engine):
    def __init__(
        self,
        cfg: EngineConfig,
        store: ModelStore,
        factory: Callable[..., Any] = _create_llama,
        timer_factory: Callable[..., Any] = threading.Timer,
        gpu_free_mb: Callable[[int], int | None] = query_gpu_free_mb,
    ):
        super().__init__(timer_factory, gpu_free_mb)
        self.cfg = cfg
        self.store = store
        self.factory = factory

    def supports_gpu(self) -> bool:
        return supports_gpu_offload()

    def is_pulled(self, model: str) -> bool:
        try:
            return self.store.path(model) is not None
        except ModelError:
            return False

    def installed(self) -> set[str]:
        return {name for name in self.store.sources if self.is_pulled(name)}

    def _load(self, selection: Selection) -> Any:
        try:
            path = self.store.path(selection.model)
        except ModelError as e:
            raise EngineError(str(e)) from e
        if path is None:
            raise EngineError(f"Model {selection.model} is not in {self.store.models_dir}")
        return self.factory(model_path=str(path), n_ctx=self.cfg.n_ctx, seed=0, verbose=False, **selection.options)

    def _close(self, llama: Any) -> None:
        llama.close()

    def chat(self, selection: Selection, system: str, user: str, max_tokens: int) -> Reply:
        if selection.model.startswith("qwen3"):
            user = f"{user} /no_think"
        with self._lock:
            self._cancel_timer()
            llama = self._ensure_loaded(selection)
            try:
                response = llama.create_chat_completion(
                    messages=[
                        {"role": "system", "content": system},
                        {"role": "user", "content": user},
                    ],
                    temperature=0,
                    repeat_penalty=1.0,
                    seed=0,
                    max_tokens=max_tokens,
                )
            except (ValueError, RuntimeError) as e:
                raise EngineError(f"Inference with {selection.model} failed: {e}") from e
            finally:
                self._start_timer(selection.keep_alive_seconds)
        choice = response["choices"][0]
        return Reply(choice["message"]["content"] or "", choice["finish_reason"] == "length")


def _create_whisper(path: str, **kwargs) -> Any:
    from faster_whisper import WhisperModel

    return WhisperModel(path, local_files_only=True, **kwargs)


class WhisperEngine(_Engine):
    def __init__(
        self,
        cfg: VoiceConfig,
        factory: Callable[..., Any] = _create_whisper,
        timer_factory: Callable[..., Any] = threading.Timer,
        gpu_free_mb: Callable[[int], int | None] = query_gpu_free_mb,
    ):
        super().__init__(timer_factory, gpu_free_mb)
        self.cfg = cfg
        self.factory = factory

    def is_pulled(self, model: str) -> bool:
        return (self.cfg.models_dir / model / "model.bin").is_file()

    def _load(self, selection: Selection) -> Any:
        if not self.is_pulled(selection.model):
            raise EngineError(f"Model {selection.model} is not in {self.cfg.models_dir}")
        return self.factory(str(self.cfg.models_dir / selection.model), **selection.options)

    def _close(self, whisper: Any) -> None:
        pass

    def transcribe(self, selection: Selection, audio: BinaryIO) -> str:
        with self._lock:
            self._cancel_timer()
            whisper = self._ensure_loaded(selection)
            try:
                # Without the VAD Whisper writes sentences of its own over silence and noise.
                segments, _ = whisper.transcribe(audio, language="en", vad_filter=True, condition_on_previous_text=False)
                return " ".join(segment.text.strip() for segment in segments).strip()
            except (ValueError, RuntimeError, OSError) as e:
                raise EngineError(f"Transcription with {selection.model} failed: {e}") from e
            finally:
                self._start_timer(selection.keep_alive_seconds)
