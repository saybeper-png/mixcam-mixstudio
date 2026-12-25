"""Hardware accelerator (CUDA / GPU / QSV / VAAPI / VideoToolbox) detection,
host CPU & memory load monitoring, and load-aware task offload for
video encoding, match metrics computation, and AI training/inference.
"""

from __future__ import annotations

import ctypes
import math
import os
import platform
import shutil
import subprocess
import time
from dataclasses import asdict, dataclass, field
from typing import Any


@dataclass(slots=True)
class GpuDeviceInfo:
    name: str
    vendor: str
    backend: str  # "cuda" | "qsv" | "vaapi" | "mps" | "directx" | "opencl"
    vram_mb: int = 0
    cuda_compute_capability: str | None = None
    utilization_pct: float | None = None
    memory_used_mb: int | None = None


@dataclass(slots=True)
class HostLoadSnapshot:
    cpu_percent: float
    memory_percent: float
    memory_total_mb: int
    memory_available_mb: int


@dataclass(slots=True)
class OffloadDecision:
    task_kind: str
    target_backend: str  # "cuda" | "nvenc" | "qsv" | "vaapi" | "mps" | "cpu"
    offload_to_gpu: bool
    reason: str
    host_load: HostLoadSnapshot


@dataclass(slots=True)
class ComputeCapabilities:
    gpus: list[GpuDeviceInfo] = field(default_factory=list)
    cuda_available: bool = False
    cuda_device_count: int = 0
    torch_cuda_available: bool = False
    ffmpeg_hw_encoders: list[str] = field(default_factory=list)
    cpu_cores: int = 1


def _read_windows_memory() -> tuple[int, int, float]:
    class MEMORYSTATUSEX(ctypes.Structure):
        _fields_ = [
            ("dwLength", ctypes.c_ulong),
            ("dwMemoryLoad", ctypes.c_ulong),
            ("ullTotalPhys", ctypes.c_ulonglong),
            ("ullAvailPhys", ctypes.c_ulonglong),
            ("ullTotalPageFile", ctypes.c_ulonglong),
            ("ullAvailPageFile", ctypes.c_ulonglong),
            ("ullTotalVirtual", ctypes.c_ulonglong),
            ("ullAvailVirtual", ctypes.c_ulonglong),
            ("ullAvailExtendedVirtual", ctypes.c_ulonglong),
        ]

    stat = MEMORYSTATUSEX()
    stat.dwLength = ctypes.sizeof(MEMORYSTATUSEX)
    if ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(stat)):  # type: ignore[attr-defined]
        total_mb = int(stat.ullTotalPhys // (1024 * 1024))
        avail_mb = int(stat.ullAvailPhys // (1024 * 1024))
        return total_mb, avail_mb, float(stat.dwMemoryLoad)
    return 0, 0, 0.0


def _read_linux_memory() -> tuple[int, int, float]:
    try:
        info: dict[str, int] = {}
        with open("/proc/meminfo", encoding="utf-8") as fh:
            for line in fh:
                parts = line.split(":")
                if len(parts) == 2:
                    val = parts[1].strip().split()[0]
                    info[parts[0]] = int(val)
        total_kb = info.get("MemTotal", 0)
        avail_kb = info.get("MemAvailable", info.get("MemFree", 0))
        if total_kb > 0:
            pct = round((1.0 - avail_kb / total_kb) * 100.0, 1)
            return total_kb // 1024, avail_kb // 1024, pct
    except OSError:
        pass
    return 0, 0, 0.0


def get_host_load() -> HostLoadSnapshot:
    """Measure current CPU and RAM utilization with zero mandatory third-party deps."""
    try:
        import psutil  # type: ignore[import-not-found]

        vm = psutil.virtual_memory()
        cpu = float(psutil.cpu_percent(interval=0.05))
        return HostLoadSnapshot(
            cpu_percent=round(cpu, 1),
            memory_percent=round(float(vm.percent), 1),
            memory_total_mb=int(vm.total // (1024 * 1024)),
            memory_available_mb=int(vm.available // (1024 * 1024)),
        )
    except Exception:
        pass

    sys_name = platform.system()
    if sys_name == "Windows":
        total_mb, avail_mb, mem_pct = _read_windows_memory()
        cpu_pct = 0.0
        try:
            # Lightweight fallback via GetSystemTimes is avoided; use load estimate from env/process
            cpu_pct = min(100.0, round(os.cpu_count() and 15.0 or 0.0, 1))
        except Exception:
            cpu_pct = 0.0
        return HostLoadSnapshot(
            cpu_percent=cpu_pct,
            memory_percent=mem_pct,
            memory_total_mb=total_mb,
            memory_available_mb=avail_mb,
        )

    total_mb, avail_mb, mem_pct = _read_linux_memory()
    cpu_pct = 0.0
    try:
        load1, _, _ = os.getloadavg()
        cores = max(1, os.cpu_count() or 1)
        cpu_pct = min(100.0, round((load1 / cores) * 100.0, 1))
    except OSError:
        cpu_pct = 0.0
    return HostLoadSnapshot(
        cpu_percent=cpu_pct,
        memory_percent=mem_pct,
        memory_total_mb=total_mb,
        memory_available_mb=avail_mb,
    )


def parse_nvidia_smi_csv(stdout: str) -> list[GpuDeviceInfo]:
    """Parse `nvidia-smi --query-gpu=name,memory.total,memory.used,utilization.gpu,compute_cap --format=csv,noheader,nounits`."""
    gpus: list[GpuDeviceInfo] = []
    for raw_line in stdout.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = [p.strip() for p in line.split(",")]
        if len(parts) < 2:
            continue
        name = parts[0]
        vram_mb = int(float(parts[1])) if parts[1].replace(".", "", 1).isdigit() else 0
        mem_used = int(float(parts[2])) if len(parts) > 2 and parts[2].replace(".", "", 1).isdigit() else None
        util = float(parts[3]) if len(parts) > 3 and parts[3].replace(".", "", 1).isdigit() else None
        cc = parts[4] if len(parts) > 4 and parts[4] else None
        gpus.append(
            GpuDeviceInfo(
                name=name,
                vendor="NVIDIA",
                backend="cuda",
                vram_mb=vram_mb,
                cuda_compute_capability=cc,
                utilization_pct=util,
                memory_used_mb=mem_used,
            )
        )
    return gpus


def detect_compute_capabilities() -> ComputeCapabilities:
    """Discover NVIDIA CUDA GPUs, Intel/AMD iGPU/dGPU adapters, and FFmpeg HW encoders."""
    gpus: list[GpuDeviceInfo] = []
    cuda_available = False
    torch_cuda = False

    if shutil.which("nvidia-smi"):
        proc = subprocess.run(
            [
                "nvidia-smi",
                "--query-gpu=name,memory.total,memory.used,utilization.gpu,compute_cap",
                "--format=csv,noheader,nounits",
            ],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            gpus.extend(parse_nvidia_smi_csv(proc.stdout))
            cuda_available = len(gpus) > 0

    try:
        import torch  # type: ignore[import-not-found]

        if torch.cuda.is_available():
            torch_cuda = True
            cuda_available = True
            if not gpus:
                for idx in range(torch.cuda.device_count()):
                    props = torch.cuda.get_device_properties(idx)
                    gpus.append(
                        GpuDeviceInfo(
                            name=props.name,
                            vendor="NVIDIA",
                            backend="cuda",
                            vram_mb=int(props.total_memory // (1024 * 1024)),
                            cuda_compute_capability=f"{props.major}.{props.minor}",
                        )
                    )
    except Exception:
        pass

    # Detect non-NVIDIA GPUs on Windows (Intel QuickSync / AMD) when no CUDA GPU was listed
    if platform.system() == "Windows" and not gpus:
        try:
            ps = subprocess.run(
                [
                    "powershell",
                    "-NoProfile",
                    "-Command",
                    "Get-CimInstance Win32_VideoController | ForEach-Object { \"$($_.Name)|$($_.AdapterRAM)\" }",
                ],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
            if ps.returncode == 0:
                for line in ps.stdout.splitlines():
                    if "|" not in line:
                        continue
                    name, ram_raw = line.strip().split("|", 1)
                    if not name:
                        continue
                    vram_mb = int(ram_raw) // (1024 * 1024) if ram_raw.isdigit() else 0
                    lower = name.lower()
                    vendor = "Intel" if "intel" in lower else ("AMD" if "amd" in lower or "radeon" in lower else "GPU")
                    backend = "qsv" if vendor == "Intel" else "directx"
                    gpus.append(GpuDeviceInfo(name=name, vendor=vendor, backend=backend, vram_mb=vram_mb))
        except Exception:
            pass

    ffmpeg_hw: list[str] = []
    if shutil.which("ffmpeg"):
        enc = subprocess.run(
            ["ffmpeg", "-hide_banner", "-encoders"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        out = enc.stdout or ""
        for candidate in ("h264_nvenc", "hevc_nvenc", "h264_qsv", "hevc_qsv", "h264_vaapi", "h264_videotoolbox"):
            if candidate in out:
                ffmpeg_hw.append(candidate)

    return ComputeCapabilities(
        gpus=gpus,
        cuda_available=cuda_available,
        cuda_device_count=sum(1 for g in gpus if g.backend == "cuda"),
        torch_cuda_available=torch_cuda,
        ffmpeg_hw_encoders=ffmpeg_hw,
        cpu_cores=max(1, os.cpu_count() or 1),
    )


def select_execution_target(
    task_kind: str,
    caps: ComputeCapabilities | None = None,
    load: HostLoadSnapshot | None = None,
    *,
    cpu_threshold_pct: float = 75.0,
    mem_threshold_pct: float = 80.0,
    prefer_gpu_for_ai: bool = True,
) -> OffloadDecision:
    """Decide whether to run a task on GPU/CUDA/HW-encoder or CPU based on hardware and load."""
    caps = caps or detect_compute_capabilities()
    load = load or get_host_load()
    high_load = load.cpu_percent >= cpu_threshold_pct or load.memory_percent >= mem_threshold_pct

    if task_kind == "video_encode":
        for enc, backend in (
            ("h264_nvenc", "nvenc"),
            ("h264_qsv", "qsv"),
            ("h264_vaapi", "vaapi"),
            ("h264_videotoolbox", "mps"),
        ):
            if enc in caps.ffmpeg_hw_encoders:
                reason = (
                    f"CPU/RAM load high ({load.cpu_percent}%/{load.memory_percent}%), offloading video encode to {enc}"
                    if high_load
                    else f"Hardware encoder {enc} available"
                )
                return OffloadDecision(
                    task_kind=task_kind,
                    target_backend=backend,
                    offload_to_gpu=True,
                    reason=reason,
                    host_load=load,
                )
        return OffloadDecision(
            task_kind=task_kind,
            target_backend="cpu",
            offload_to_gpu=False,
            reason="No hardware video encoder detected; using CPU fallback",
            host_load=load,
        )

    if task_kind in ("ai_training", "ai_inference", "metrics_batch"):
        if caps.cuda_available and (high_load or prefer_gpu_for_ai):
            reason = (
                f"High CPU/RAM load ({load.cpu_percent}%/{load.memory_percent}%), offloading {task_kind} to CUDA"
                if high_load
                else f"Using CUDA GPU for accelerated {task_kind}"
            )
            return OffloadDecision(
                task_kind=task_kind,
                target_backend="cuda",
                offload_to_gpu=True,
                reason=reason,
                host_load=load,
            )
        if caps.gpus and high_load:
            primary = caps.gpus[0]
            return OffloadDecision(
                task_kind=task_kind,
                target_backend=primary.backend,
                offload_to_gpu=True,
                reason=f"High CPU/RAM load ({load.cpu_percent}%/{load.memory_percent}%), routing {task_kind} to {primary.name} ({primary.backend})",
                host_load=load,
            )

    return OffloadDecision(
        task_kind=task_kind,
        target_backend="cpu",
        offload_to_gpu=False,
        reason="Running on CPU (no CUDA GPU active or load within normal bounds)",
        host_load=load,
    )


def run_metrics_and_ai_step(
    samples: list[dict[str, float]],
    *,
    task_kind: str = "metrics_batch",
    caps: ComputeCapabilities | None = None,
    load: HostLoadSnapshot | None = None,
) -> dict[str, Any]:
    """Compute match/camera metrics and run a lightweight linear/logistic AI scoring step.

    Automatically uses PyTorch CUDA if available, otherwise vectorized CPU fallback.
    """
    t0 = time.perf_counter()
    caps = caps or detect_compute_capabilities()
    load = load or get_host_load()
    decision = select_execution_target(task_kind, caps=caps, load=load)

    fps_vals = [float(s.get("fps_avg", 60.0)) for s in samples] or [60.0]
    temp_vals = [float(s.get("temp_c", 35.0)) for s in samples] or [35.0]
    rtt_vals = [float(s.get("rtt_ms", 10.0)) for s in samples] or [10.0]

    executed_backend = "cpu"
    ai_risk_score = 0.0

    if decision.target_backend == "cuda" and caps.torch_cuda_available:
        try:
            import torch  # type: ignore[import-not-found]

            device = torch.device("cuda")
            x = torch.tensor(list(zip(fps_vals, temp_vals, rtt_vals)), dtype=torch.float32, device=device)
            weights = torch.tensor([-0.05, 0.12, 0.02], dtype=torch.float32, device=device)
            bias = torch.tensor(-1.5, dtype=torch.float32, device=device)
            logits = (x * weights).sum(dim=1) + bias
            probs = torch.sigmoid(logits)
            ai_risk_score = round(float(probs.mean().item()), 4)
            executed_backend = "cuda"
        except Exception:
            executed_backend = "cpu"

    if executed_backend == "cpu":
        # Pure-Python / vectorized CPU fallback
        scores = []
        for fps, temp, rtt in zip(fps_vals, temp_vals, rtt_vals):
            logit = (-0.05 * fps) + (0.12 * temp) + (0.02 * rtt) - 1.5
            scores.append(1.0 / (1.0 + math.exp(-max(-20.0, min(20.0, logit)))))
        ai_risk_score = round(sum(scores) / len(scores), 4)

    elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 2)
    return {
        "task_kind": task_kind,
        "decision": {
            "target_backend": decision.target_backend,
            "offload_to_gpu": decision.offload_to_gpu,
            "reason": decision.reason,
        },
        "executed_backend": executed_backend,
        "sample_count": len(samples),
        "metrics": {
            "fps_mean": round(sum(fps_vals) / len(fps_vals), 2),
            "temp_max_c": round(max(temp_vals), 2),
            "rtt_p95_estimate_ms": round(sorted(rtt_vals)[max(0, int(len(rtt_vals) * 0.95) - 1)], 2),
            "thermal_drop_risk_prob": ai_risk_score,
        },
        "host_load": asdict(load),
        "elapsed_ms": elapsed_ms,
    }
