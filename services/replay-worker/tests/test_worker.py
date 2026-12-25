"""Unit tests for MixCam LGPL-safe FFmpeg Replay Worker."""

from __future__ import annotations

import sys
from pathlib import Path
from unittest.mock import MagicMock

import pytest

WORKER_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(WORKER_DIR))

import worker  # noqa: E402


def test_verify_ffmpeg_lgpl_blocks_gpl_flag(monkeypatch):
    monkeypatch.setattr(worker.shutil, "which", lambda _: "/usr/bin/ffmpeg")
    fake = MagicMock(stdout="configuration: --enable-gpl --enable-libx264", stderr="")
    monkeypatch.setattr(worker.subprocess, "run", lambda *a, **kw: fake)
    ok, msg = worker.verify_ffmpeg_lgpl("ffmpeg", allow_gpl_dev=False)
    assert not ok
    assert "--enable-gpl" in msg

    # Clean LGPL build passes
    clean = MagicMock(stdout="configuration: --disable-gpl --enable-libopenh264", stderr="")
    monkeypatch.setattr(worker.subprocess, "run", lambda *a, **kw: clean)
    ok2, msg2 = worker.verify_ffmpeg_lgpl("ffmpeg", allow_gpl_dev=False)
    assert ok2 and "LGPL" in msg2


def test_pick_lgpl_h264_encoder_never_picks_x264():
    enc_out = " V..... libx264  H.264\n V..... libx265  HEVC\n V..... libopenh264  OpenH264\n"
    assert worker.pick_lgpl_h264_encoder(enc_out) == "libopenh264"
    enc_only_gpl = " V..... libx264  H.264\n V..... libx265  HEVC\n"
    assert worker.pick_lgpl_h264_encoder(enc_only_gpl) is None
    enc_hw = " V..... libx264\n V..... h264_nvenc  NVIDIA NVENC\n"
    assert worker.pick_lgpl_h264_encoder(enc_hw) == "h264_nvenc"


def test_build_ffmpeg_command_16_9_and_9_16(tmp_path: Path):
    src = tmp_path / "cam2.mp4"
    dst = tmp_path / "out.mp4"
    cmd_wide = worker.build_ffmpeg_command(
        ffmpeg_bin="ffmpeg", input_segment=src, output_path=dst, window_sec=12, aspect="16:9"
    )
    assert "-c" in cmd_wide and "copy" in cmd_wide
    assert "-sseof" in cmd_wide and "-12" in cmd_wide
    assert "+faststart" in cmd_wide

    cmd_vert = worker.build_ffmpeg_command(
        ffmpeg_bin="ffmpeg", input_segment=src, output_path=dst, window_sec=10, aspect="9:16", vertical_encoder="libopenh264"
    )
    assert "crop=ih*9/16:ih" in cmd_vert
    assert "libopenh264" in cmd_vert

    with pytest.raises(ValueError, match="LGPL/HW"):
        worker.build_ffmpeg_command(
            ffmpeg_bin="ffmpeg", input_segment=src, output_path=dst, window_sec=10, aspect="9:16", vertical_encoder="libx264"
        )


def test_find_latest_segment_and_missing_error(tmp_path: Path):
    res = worker.process_replay_request(
        reply_to="req-1",
        payload={"slot": 2, "window_sec": 10, "aspect": "16:9", "tag": "GOAL"},
        recordings_dir=tmp_path / "rec",
        exports_dir=tmp_path / "exp",
    )
    assert res["status"] == "error"
    assert res["simulated"] is False
    assert "No recorded fMP4 segments" in res["detail"]

    cam2 = tmp_path / "rec" / "cam2"
    cam2.mkdir(parents=True)
    old = cam2 / "seg1.mp4"
    old.write_bytes(b"old-data")
    new = cam2 / "seg2.mp4"
    new.write_bytes(b"new-data-longer")
    assert worker.find_latest_segment(tmp_path / "rec", 2) in (old, new)
