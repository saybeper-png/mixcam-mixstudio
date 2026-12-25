"""Progressive fMP4 chunk uploader queue (ADR-006 Camera-to-Cloud seam).

Tracks closed 1-second fMP4/MP4 segments, computes SHA-256 checksums,
and uploads them via a pluggable sender callback (HTTP PUT / S3 presigned URL / NAS)
with exponential retry backoff.
"""

from __future__ import annotations

import hashlib
import time
from collections import deque
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            chunk = fh.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


@dataclass(slots=True)
class ChunkUploadJob:
    match_id: str
    slot: int
    file_path: Path
    sha256_hex: str
    size_bytes: int
    attempts: int = 0
    max_attempts: int = 3
    status: str = "queued"  # "queued" | "uploaded" | "failed"
    last_error: str | None = None
    next_retry_at: float = 0.0
    enqueued_at: float = field(default_factory=time.time)


class ProgressiveChunkUploader:
    """In-memory retry queue for uploading closed fMP4 recording segments."""

    def __init__(
        self,
        sender: Callable[[ChunkUploadJob], bool],
        *,
        max_attempts: int = 3,
        initial_backoff_sec: float = 1.5,
        max_backoff_sec: float = 30.0,
    ) -> None:
        self._sender = sender
        self._max_attempts = max_attempts
        self._initial_backoff = initial_backoff_sec
        self._max_backoff = max_backoff_sec
        self._queue: deque[ChunkUploadJob] = deque()
        self.uploaded: list[ChunkUploadJob] = []
        self.failed: list[ChunkUploadJob] = []

    def enqueue(self, match_id: str, slot: int, file_path: Path) -> ChunkUploadJob:
        if not file_path.is_file():
            raise FileNotFoundError(f"Chunk file not found: {file_path}")
        job = ChunkUploadJob(
            match_id=match_id,
            slot=int(slot),
            file_path=file_path,
            sha256_hex=sha256_file(file_path),
            size_bytes=file_path.stat().st_size,
            max_attempts=self._max_attempts,
        )
        self._queue.append(job)
        return job

    def process_due(self, *, now: float | None = None) -> int:
        """Process all queued jobs whose retry backoff window has elapsed."""
        ts = time.time() if now is None else now
        processed = 0
        pending_next: deque[ChunkUploadJob] = deque()

        while self._queue:
            job = self._queue.popleft()
            if job.next_retry_at > ts:
                pending_next.append(job)
                continue

            processed += 1
            job.attempts += 1
            try:
                ok = bool(self._sender(job))
            except Exception as exc:
                ok = False
                job.last_error = str(exc)

            if ok:
                job.status = "uploaded"
                job.last_error = None
                self.uploaded.append(job)
            elif job.attempts >= job.max_attempts:
                job.status = "failed"
                if not job.last_error:
                    job.last_error = "Upload sender returned False"
                self.failed.append(job)
            else:
                delay = min(self._max_backoff, self._initial_backoff * (2 ** (job.attempts - 1)))
                job.next_retry_at = ts + delay
                pending_next.append(job)

        self._queue = pending_next
        return processed

    def stats(self) -> dict[str, int]:
        return {
            "queued": len(self._queue),
            "uploaded": len(self.uploaded),
            "failed": len(self.failed),
            "uploaded_bytes": sum(j.size_bytes for j in self.uploaded),
        }
