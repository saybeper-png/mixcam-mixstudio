"""LGPL-safe PGM Output Multi-Streamer & Audio Mixer builder (Stage 2).

Builds FFmpeg commands to mix audio channels (gain, mute, ms lip-sync delay, ducking)
and push a live program stream simultaneously to 1..3 RTMP/RTMPS/SRT destinations
(YouTube, VK Video, Twitch, custom relay), strictly enforcing ADR-005
(LGPL-2.1+ encoders only — never GPL libx264/libx265).
"""

from __future__ import annotations

import shutil
import subprocess
import time
from dataclasses import asdict, dataclass, field
from typing import Any, Sequence

ALLOWED_SCHEMES = ("rtmp://", "rtmps://", "srt://")
FORBIDDEN_CODECS = ("libx264", "libx265", "x264", "x265")


@dataclass(slots=True)
class OutputDestination:
    name: str
    url: str
    enabled: bool = True


@dataclass(slots=True)
class AudioChannelMix:
    slot: int
    gain_pct: int = 80    # 0..150%
    mute: bool = False
    delay_ms: int = 0     # 0..500 ms lip-sync offset


def validate_destinations(destinations: Sequence[OutputDestination], *, max_outputs: int = 3) -> list[OutputDestination]:
    enabled = [d for d in destinations if d.enabled]
    if len(enabled) > max_outputs:
        raise ValueError(f"At most {max_outputs} simultaneous PGM outputs are supported, got {len(enabled)}")
    for d in enabled:
        if not any(d.url.startswith(scheme) for scheme in ALLOWED_SCHEMES):
            raise ValueError(f"Unsupported output URL scheme for {d.name}: {d.url}")
    return enabled


def build_tee_muxer_target(destinations: Sequence[OutputDestination]) -> str:
    enabled = validate_destinations(destinations)
    if not enabled:
        raise ValueError("No enabled PGM output destinations")
    parts: list[str] = []
    for d in enabled:
        fmt = "mpegts" if d.url.startswith("srt://") else "flv"
        parts.append(f"[f={fmt}:onfail=ignore]{d.url}")
    return "|".join(parts)


def build_pgm_audio_filter_graph(
    channels: Sequence[AudioChannelMix],
    *,
    ducking: bool = False,
) -> str:
    """Build an FFmpeg filter_complex audio graph with per-channel gain, mute, delay, and amix."""
    active = [ch for ch in channels if not ch.mute and ch.gain_pct > 0]
    if not active:
        return "anullsrc=r=48000:cl=stereo[aout]"

    chains: list[str] = []
    mix_labels: list[str] = []
    for idx, ch in enumerate(active):
        vol = round(max(0.0, min(1.5, ch.gain_pct / 100.0)), 2)
        delay = max(0, min(500, int(ch.delay_ms)))
        in_label = f"[0:a:{idx}?]"
        out_label = f"[a{idx}]"
        filters: list[str] = []
        if delay > 0:
            filters.append(f"adelay={delay}|{delay}")
        filters.append(f"volume={vol}")
        chains.append(f"{in_label}{','.join(filters)}{out_label}")
        mix_labels.append(out_label)

    if len(mix_labels) == 1:
        single_chain = chains[0].rsplit("[", 1)[0]
        tail = ",dynaudnorm[aout]" if ducking else "[aout]"
        return f"{single_chain}{tail}"

    norm = ",dynaudnorm" if ducking else ""
    chains.append(f"{''.join(mix_labels)}amix=inputs={len(mix_labels)}:normalize=0{norm}[aout]")
    return ";".join(chains)


def build_pgm_output_command(
    *,
    ffmpeg_bin: str,
    input_url: str,
    destinations: Sequence[OutputDestination],
    video_encoder: str = "copy",
    audio_channels: Sequence[AudioChannelMix] = (),
    ducking: bool = False,
    mode: str = "single",
    secondary_input_url: str | None = None,
    overlay_text: str | None = None,
) -> list[str]:
    if video_encoder in FORBIDDEN_CODECS:
        raise ValueError(f"Forbidden GPL encoder requested: {video_encoder} (ADR-005 requires LGPL-2.1+)")
    tee_target = build_tee_muxer_target(destinations)
    cmd = [
        ffmpeg_bin,
        "-hide_banner",
        "-loglevel",
        "warning",
        "-re",
        "-i",
        input_url,
    ]
    uses_compositor = mode in ("split50", "pip") and bool(secondary_input_url)
    if uses_compositor and secondary_input_url:
        cmd.extend(["-re", "-i", secondary_input_url])

    filters: list[str] = []
    video_map = "0:v?"
    if uses_compositor:
        if mode == "split50":
            filters.append("[0:v]scale=960:1080[v0];[1:v]scale=960:1080[v1];[v0][v1]hstack=inputs=2[vcomp]")
        else:
            filters.append("[0:v]scale=1920:1080[vmain];[1:v]scale=480:270[vpip];[vmain][vpip]overlay=W-w-24:H-h-24[vcomp]")
        video_map = "[vcomp]"

    if overlay_text:
        safe_txt = overlay_text.replace("'", "").replace(":", " ")
        src = video_map if video_map.startswith("[") else "[0:v]"
        filters.append(
            f"{src}drawtext=text='{safe_txt}':x=24:y=24:fontsize=28:fontcolor=white:box=1:boxcolor=black@0.65[vout]"
        )
        video_map = "[vout]"

    audio_map = "0:a?"
    if audio_channels:
        af = build_pgm_audio_filter_graph(audio_channels, ducking=ducking)
        filters.append(af)
        audio_map = "[aout]"

    if filters:
        if video_encoder == "copy":
            video_encoder = "libopenh264"
        cmd.extend(["-filter_complex", ";".join(filters)])

    cmd.extend(["-map", video_map, "-c:v", video_encoder, "-map", audio_map])
    if audio_channels:
        cmd.extend(["-c:a", "aac", "-b:a", "128k"])
    else:
        cmd.extend(["-c:a", "copy"])

    cmd.extend(["-f", "tee", tee_target])
    return cmd


@dataclass
class PgmOutputManager:
    ffmpeg_bin: str = "ffmpeg"
    _proc: subprocess.Popen[bytes] | None = field(default=None, init=False, repr=False)
    _destinations: list[OutputDestination] = field(default_factory=list, init=False)
    _started_at: float | None = field(default=None, init=False)
    _last_command: list[str] = field(default_factory=list, init=False)

    def start(
        self,
        *,
        input_url: str,
        destinations: Sequence[OutputDestination],
        video_encoder: str = "copy",
        audio_channels: Sequence[AudioChannelMix] = (),
        ducking: bool = False,
        dry_run: bool = False,
    ) -> dict[str, Any]:
        self.stop()
        cmd = build_pgm_output_command(
            ffmpeg_bin=self.ffmpeg_bin,
            input_url=input_url,
            destinations=destinations,
            video_encoder=video_encoder,
            audio_channels=audio_channels,
            ducking=ducking,
        )
        self._destinations = validate_destinations(destinations)
        self._last_command = cmd
        self._started_at = time.time()

        if dry_run or not shutil.which(self.ffmpeg_bin):
            return self.status() | {"dry_run": True}

        self._proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return self.status()

    def stop(self) -> dict[str, Any]:
        if self._proc is not None and self._proc.poll() is None:
            self._proc.terminate()
            try:
                self._proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self._proc.kill()
        self._proc = None
        self._started_at = None
        return self.status()

    def status(self) -> dict[str, Any]:
        running = self._proc is not None and self._proc.poll() is None
        return {
            "running": running,
            "pid": self._proc.pid if running and self._proc else None,
            "destinations": [asdict(d) for d in self._destinations],
            "uptime_sec": round(time.time() - self._started_at, 1) if running and self._started_at else 0.0,
            "command_preview": " ".join(self._last_command),
        }
