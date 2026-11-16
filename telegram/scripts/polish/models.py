import fnmatch
from pathlib import Path

from polish.config import Config


class ModelError(RuntimeError):
    pass


class ModelStore:
    def __init__(self, cfg: Config):
        self.models_dir = cfg.engine.models_dir
        self.sources = cfg.models

    def _source(self, name: str):
        if name not in self.sources:
            raise ModelError(f"Unknown model {name!r}. Known models: {', '.join(sorted(self.sources))}")
        return self.sources[name]

    def _dir(self, name: str) -> Path:
        return self.models_dir / name.replace(":", "-").replace("/", "-")

    def path(self, name: str) -> Path | None:
        pattern = self._source(name).file
        directory = self._dir(name)
        if not directory.is_dir():
            return None
        matches = sorted(p for p in directory.iterdir() if fnmatch.fnmatchcase(p.name, pattern))
        return matches[0] if matches else None
