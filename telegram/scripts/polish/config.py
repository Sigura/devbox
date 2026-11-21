import os
import tomllib
from dataclasses import dataclass, field
from pathlib import Path

DEFAULTS = Path(__file__).with_name("default_config.toml")


@dataclass(frozen=True)
class EngineConfig:
    models_dir: Path | None
    n_ctx: int


@dataclass(frozen=True)
class VoiceConfig:
    models_dir: Path | None
    gpu_model: str
    gpu_compute_type: str
    min_free_vram_mb: int
    cpu_model: str
    cpu_compute_type: str
    keep_alive_seconds: float


@dataclass(frozen=True)
class ModelSource:
    repo: str
    file: str


@dataclass(frozen=True)
class Tier:
    model: str
    keep_alive_seconds: float
    candidates: tuple[str, ...] = ()
    min_free_vram_mb: int = 0
    options: dict = field(default_factory=dict)


@dataclass(frozen=True)
class SelectionConfig:
    cache_seconds: float
    gpu_tiers: tuple[Tier, ...]
    cpu: Tier
    gpus: tuple[int, ...] = ()


@dataclass(frozen=True)
class Config:
    engine: EngineConfig
    models: dict[str, ModelSource]
    selection: SelectionConfig
    voice: VoiceConfig

    def all_models(self) -> list[str]:
        tiers = (*self.selection.gpu_tiers, self.selection.cpu)
        names = [name for tier in tiers for name in (tier.model, *tier.candidates)]
        return list(dict.fromkeys(names))


def _merge(base: dict, override: dict) -> dict:
    merged = dict(base)
    for key, value in override.items():
        if isinstance(value, dict) and isinstance(merged.get(key), dict):
            merged[key] = _merge(merged[key], value)
        else:
            merged[key] = value
    return merged


def _tier(raw: dict) -> Tier:
    return Tier(**{**raw, "candidates": tuple(raw.get("candidates", ()))})


def _dir(configured: str, env: str) -> Path | None:
    value = configured or os.environ.get(env, "")
    return Path(value).expanduser() if value else None


def _build(raw: dict) -> Config:
    selection = raw["selection"]
    engine = raw["engine"]
    models = {name: ModelSource(**source) for name, source in raw["models"].items()}
    tiers = sorted((_tier(t) for t in selection["gpu_tiers"]), key=lambda t: -t.min_free_vram_mb)
    cfg = Config(
        engine=EngineConfig(
            models_dir=_dir(engine["models_dir"], "TG_POLISH_MODELS"),
            n_ctx=engine["n_ctx"],
        ),
        models=models,
        selection=SelectionConfig(
            cache_seconds=selection["cache_seconds"],
            gpu_tiers=tuple(tiers),
            cpu=_tier(selection["cpu"]),
            gpus=tuple(selection["gpus"]),
        ),
        voice=VoiceConfig(**{**raw["voice"], "models_dir": _dir(raw["voice"]["models_dir"], "TG_VOICE_MODELS")}),
    )
    unknown = set(cfg.all_models()) - set(models)
    if unknown:
        raise ValueError(f"Models used in [selection] have no [models] entry: {sorted(unknown)}")
    return cfg


def load_config(path: Path) -> Config:
    defaults = tomllib.loads(DEFAULTS.read_text(encoding="utf-8"))
    user = tomllib.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    return _build(_merge(defaults, user))
