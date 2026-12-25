"""Unit and API tests for GPU/CUDA detection and load-aware CPU/RAM offload."""

from __future__ import annotations

import sys
from pathlib import Path

from fastapi.testclient import TestClient

CP_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(CP_DIR))

from accelerator import (  # noqa: E402
    ComputeCapabilities,
    GpuDeviceInfo,
    HostLoadSnapshot,
    parse_nvidia_smi_csv,
    run_metrics_and_ai_step,
    select_execution_target,
)
from config import Settings, load_settings  # noqa: E402
import server  # noqa: E402


def _make_settings(tmp_path: Path) -> Settings:
    base = load_settings(dotenv_path=tmp_path / "none.env")
    return Settings(**{
        **base.__dict__,
        "env": "dev",
        "auth_token": "admin-secret-token-1234567890",
        "viewer_token": "viewer-secret-token-1234567890",
        "jwt_secret": "jwt-secret-key-for-tests-1234567890",
        "require_auth": True,
        "db_path": tmp_path / "accel.sqlite",
    })


def test_parse_nvidia_smi_csv():
    csv = "NVIDIA GeForce RTX 3060, 12288, 1024, 18, 8.6\n"
    gpus = parse_nvidia_smi_csv(csv)
    assert len(gpus) == 1
    assert gpus[0].name == "NVIDIA GeForce RTX 3060"
    assert gpus[0].backend == "cuda"
    assert gpus[0].vram_mb == 12288
    assert gpus[0].cuda_compute_capability == "8.6"


def test_select_execution_target_offloads_on_high_cpu_or_ram():
    caps_cuda = ComputeCapabilities(
        gpus=[GpuDeviceInfo(name="RTX 3060", vendor="NVIDIA", backend="cuda", vram_mb=12288)],
        cuda_available=True,
        cuda_device_count=1,
        torch_cuda_available=True,
        ffmpeg_hw_encoders=["h264_nvenc"],
        cpu_cores=8,
    )
    high_load = HostLoadSnapshot(cpu_percent=88.0, memory_percent=84.0, memory_total_mb=16384, memory_available_mb=2048)

    d_vid = select_execution_target("video_encode", caps=caps_cuda, load=high_load)
    assert d_vid.offload_to_gpu is True
    assert d_vid.target_backend == "nvenc"
    assert "88.0%" in d_vid.reason

    d_ai = select_execution_target("ai_training", caps=caps_cuda, load=high_load)
    assert d_ai.offload_to_gpu is True
    assert d_ai.target_backend == "cuda"

    # Non-CUDA Intel iGPU still triggers offload under high CPU/RAM load
    caps_igpu = ComputeCapabilities(
        gpus=[GpuDeviceInfo(name="Intel HD Graphics 620", vendor="Intel", backend="qsv", vram_mb=1024)],
        cuda_available=False,
        ffmpeg_hw_encoders=["h264_qsv"],
        cpu_cores=4,
    )
    d_metrics = select_execution_target("metrics_batch", caps=caps_igpu, load=high_load)
    assert d_metrics.offload_to_gpu is True
    assert d_metrics.target_backend == "qsv"


def test_run_metrics_and_ai_step_cpu_fallback():
    res = run_metrics_and_ai_step(
        [{"fps_avg": 59.8, "temp_c": 37.5, "rtt_ms": 11.0}, {"fps_avg": 55.0, "temp_c": 44.0, "rtt_ms": 22.0}],
        task_kind="ai_training",
        caps=ComputeCapabilities(cpu_cores=4),
        load=HostLoadSnapshot(cpu_percent=20.0, memory_percent=40.0, memory_total_mb=8192, memory_available_mb=4900),
    )
    assert res["task_kind"] == "ai_training"
    assert res["executed_backend"] == "cpu"
    assert res["sample_count"] == 2
    assert 0.0 <= res["metrics"]["thermal_drop_risk_prob"] <= 1.0


def test_compute_endpoints_require_auth_and_return_metrics(tmp_path: Path):
    app = server.create_app(_make_settings(tmp_path))
    with TestClient(app) as client:
        assert client.get("/api/system/compute").status_code == 401
        r = client.get("/api/system/compute", headers={"Authorization": "Bearer admin-secret-token-1234567890"})
        assert r.status_code == 200
        data = r.json()
        assert "capabilities" in data
        assert "host_load" in data
        assert "policies" in data

        r2 = client.post(
            "/api/system/compute/run-metrics",
            headers={"Authorization": "Bearer admin-secret-token-1234567890"},
            json={"task_kind": "ai_training", "samples": [{"fps_avg": 60.0, "temp_c": 35.0, "rtt_ms": 9.0}]},
        )
        assert r2.status_code == 200
        body = r2.json()
        assert body["task_kind"] == "ai_training"
        assert body["sample_count"] == 1
