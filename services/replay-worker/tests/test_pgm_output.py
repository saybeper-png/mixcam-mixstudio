"""Unit tests for LGPL-safe PGM Output Multi-Streamer builder."""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

RW_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(RW_DIR))

from pgm_output import (  # noqa: E402
    AudioChannelMix,
    OutputDestination,
    PgmOutputManager,
    build_pgm_audio_filter_graph,
    build_pgm_output_command,
    build_tee_muxer_target,
)


def test_build_tee_muxer_multi_output_flv_and_srt():
    dests = [
        OutputDestination(name="YouTube", url="rtmps://a.rtmp.youtube.com/live2/key1"),
        OutputDestination(name="VK", url="rtmp://ovsu.mycdn.me/input/key2"),
        OutputDestination(name="Relay", url="srt://192.168.0.10:9000?mode=caller"),
    ]
    tee = build_tee_muxer_target(dests)
    assert "[f=flv:onfail=ignore]rtmps://a.rtmp.youtube.com/live2/key1" in tee
    assert "[f=flv:onfail=ignore]rtmp://ovsu.mycdn.me/input/key2" in tee
    assert "[f=mpegts:onfail=ignore]srt://192.168.0.10:9000?mode=caller" in tee


def test_pgm_output_blocks_gpl_and_over_3_outputs():
    dests = [OutputDestination(name=f"Out{i}", url=f"rtmp://host/app/k{i}") for i in range(4)]
    with pytest.raises(ValueError, match="At most 3"):
        build_tee_muxer_target(dests)

    with pytest.raises(ValueError, match="Forbidden GPL encoder"):
        build_pgm_output_command(
            ffmpeg_bin="ffmpeg",
            input_url="srt://127.0.0.1:8890?streamid=read:pgm",
            destinations=dests[:1],
            video_encoder="libx264",
        )

    cmd = build_pgm_output_command(
        ffmpeg_bin="ffmpeg",
        input_url="srt://127.0.0.1:8890?streamid=read:pgm",
        destinations=dests[:2],
        video_encoder="h264_qsv",
    )
    assert "-f" in cmd and "tee" in cmd
    assert "h264_qsv" in cmd


def test_audio_filter_graph_and_dry_run_manager():
    af = build_pgm_audio_filter_graph(
        [
            AudioChannelMix(slot=1, gain_pct=80, mute=False, delay_ms=120),
            AudioChannelMix(slot=2, gain_pct=100, mute=True, delay_ms=0),
            AudioChannelMix(slot=4, gain_pct=110, mute=False, delay_ms=0),
        ],
        ducking=True,
    )
    assert "adelay=120|120" in af
    assert "amix=inputs=2" in af
    assert "dynaudnorm" in af

    mgr = PgmOutputManager()
    st = mgr.start(
        input_url="srt://127.0.0.1:8890?streamid=read:cam1",
        destinations=[OutputDestination(name="YT", url="rtmp://host/app/key")],
        audio_channels=[AudioChannelMix(slot=1, gain_pct=90, mute=False, delay_ms=50)],
        dry_run=True,
    )
    assert st["dry_run"] is True
    assert "-filter_complex" in st["command_preview"]


def test_pgm_compositor_split50_and_pip_with_overlay():
    dests = [OutputDestination(name="YT", url="rtmp://host/app/key")]
    cmd_split = build_pgm_output_command(
        ffmpeg_bin="ffmpeg",
        input_url="srt://mediamtx:8890?streamid=read:cam2",
        secondary_input_url="srt://mediamtx:8890?streamid=read:cam1",
        mode="split50",
        overlay_text="MIKA 2:1 ARSENAL",
        destinations=dests,
    )
    joined = " ".join(cmd_split)
    assert "hstack=inputs=2" in joined
    assert "drawtext=" in joined
    assert "libopenh264" in joined

    cmd_pip = build_pgm_output_command(
        ffmpeg_bin="ffmpeg",
        input_url="srt://mediamtx:8890?streamid=read:cam2",
        secondary_input_url="srt://mediamtx:8890?streamid=read:cam4",
        mode="pip",
        video_encoder="h264_qsv",
        destinations=dests,
    )
    assert "overlay=W-w-24:H-h-24" in " ".join(cmd_pip)
