"""Unit tests for ProgressiveChunkUploader (ADR-006 C2C seam)."""

from __future__ import annotations

import sys
from pathlib import Path

RW_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(RW_DIR))

from chunk_uploader import ProgressiveChunkUploader, sha256_file  # noqa: E402


def test_chunk_uploader_success_and_sha256(tmp_path: Path):
    seg = tmp_path / "cam1_0001.mp4"
    seg.write_bytes(b"fake-fmp4-segment-payload")
    seen: list[str] = []

    uploader = ProgressiveChunkUploader(sender=lambda job: (seen.append(job.sha256_hex) is None))
    job = uploader.enqueue("match_01", 1, seg)
    assert job.sha256_hex == sha256_file(seg)

    processed = uploader.process_due(now=100.0)
    assert processed == 1
    assert uploader.stats() == {
        "queued": 0,
        "uploaded": 1,
        "failed": 0,
        "uploaded_bytes": len(b"fake-fmp4-segment-payload"),
    }
    assert seen == [job.sha256_hex]


def test_chunk_uploader_retry_backoff_and_exhaustion(tmp_path: Path):
    seg = tmp_path / "cam2_0001.mp4"
    seg.write_bytes(b"segment-data")
    calls = 0

    def flaky_sender(_job) -> bool:
        nonlocal calls
        calls += 1
        return calls == 2

    uploader = ProgressiveChunkUploader(sender=flaky_sender, max_attempts=3, initial_backoff_sec=2.0)
    uploader.enqueue("match_02", 2, seg)

    # Attempt 1 fails -> rescheduled for now=102.0
    uploader.process_due(now=100.0)
    assert uploader.stats()["queued"] == 1
    assert uploader.stats()["uploaded"] == 0

    # Too early -> skipped
    assert uploader.process_due(now=101.0) == 0

    # Attempt 2 succeeds
    assert uploader.process_due(now=102.5) == 1
    assert uploader.stats()["uploaded"] == 1
    assert uploader.stats()["failed"] == 0

    # Permanent failure marks job failed after max_attempts
    always_fail = ProgressiveChunkUploader(sender=lambda _j: False, max_attempts=2, initial_backoff_sec=1.0)
    always_fail.enqueue("match_03", 1, seg)
    always_fail.process_due(now=10.0)
    always_fail.process_due(now=12.0)
    assert always_fail.stats()["failed"] == 1
    assert always_fail.stats()["queued"] == 0
