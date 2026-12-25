"""Draft 2020-12 JSON Schema validator for MixCam Control v0.1 messages."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import jsonschema

KNOWN_COMMAND_TYPES = frozenset({
    "camera.register",
    "tally.set",
    "recording.start",
    "recording.stop",
    "scene.switch",
    "replay.trigger",
    "replay.ready",
    "score.update",
    "telemetry.report",
    "failover.promote",
    "event.mark",
})


class ProtocolValidator:
    def __init__(self, schema_path: Path | None) -> None:
        if schema_path is None or not schema_path.is_file():
            raise FileNotFoundError(f"MixCam Control JSON Schema not found: {schema_path}")
        self.schema_path = schema_path
        self.schema = json.loads(schema_path.read_text(encoding="utf-8"))
        self._validator = jsonschema.Draft202012Validator(self.schema)

    def validate(self, message: Any) -> str | None:
        """Return None if valid, or a concise human-readable error string."""
        if not isinstance(message, dict):
            return "Message must be a JSON object"
        errors = sorted(self._validator.iter_errors(message), key=lambda e: list(e.absolute_path))
        if not errors:
            return None
        first = errors[0]
        path = ".".join(str(p) for p in first.absolute_path)
        loc = f" at '{path}'" if path else ""
        return f"{first.message}{loc}"
