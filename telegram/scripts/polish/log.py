import sys
import time


class _Logger:
    """loguru's call style ("text {}", value) on stderr, which docker logs keeps."""

    def _write(self, level: str, message: str, *args) -> None:
        sys.stderr.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')} tg-polish {level}: {message.format(*args)}\n")
        sys.stderr.flush()

    def info(self, message: str, *args) -> None:
        self._write("info", message, *args)

    def warning(self, message: str, *args) -> None:
        self._write("warning", message, *args)

    def error(self, message: str, *args) -> None:
        self._write("error", message, *args)


logger = _Logger()
