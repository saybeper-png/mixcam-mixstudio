#!/usr/bin/env python3
"""API / WS command latency benchmark (TZ v1.5 SLO: <60 ms p95 for 500 commands)."""

from __future__ import annotations

import argparse
import os
import statistics
import sys
import tempfile
import time
import uuid
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT_DIR / "services" / "control-plane"))


def percentile(sorted_vals: list[float], pct: float) -> float:
    if not sorted_vals:
        return 0.0
    idx = min(len(sorted_vals) - 1, int(round((pct / 100.0) * (len(sorted_vals) - 1))))
    return sorted_vals[idx]


def main() -> int:
    parser = argparse.ArgumentParser(description="Benchmark 500 WebSocket commands against <60ms p95 SLO")
    parser.add_argument("--count", type=int, default=500)
    parser.add_argument("--p95-limit-ms", type=float, default=60.0)
    args = parser.parse_args()

    from fastapi.testclient import TestClient
    from config import load_settings
    import server

    with tempfile.TemporaryDirectory() as tmp:
        os.environ["MIXCAM_DB_PATH"] = str(Path(tmp) / "bench.sqlite")
        os.environ["MIXCAM_AUTO_FAILOVER"] = "false"
        os.environ["MIXCAM_RATE_LIMIT_PER_SEC"] = "10000"
        app = server.create_app(load_settings())
        token = os.getenv("MIXCAM_AUTH_TOKEN", "dev-secret-token")

        latencies_ms: list[float] = []
        with TestClient(app) as client:
            with client.websocket_connect(f"/ws/v1?token={token}") as ws:
                for _ in range(3):
                    ws.receive_json()
                for i in range(args.count):
                    t0 = time.perf_counter_ns()
                    ws.send_json({
                        "id": str(uuid.uuid4()),
                        "type": "tally.set",
                        "ts_ms": int(time.time() * 1000),
                        "token": token,
                        "payload": {"slot": (i % 4) + 1, "state": "PGM", "lock_oled": True},
                    })
                    ack = ws.receive_json()
                    assert ack["type"] == "ack", ack
                    latencies_ms.append((time.perf_counter_ns() - t0) / 1_000_000.0)

    latencies_ms.sort()
    p50 = statistics.median(latencies_ms)
    p95 = percentile(latencies_ms, 95)
    p99 = percentile(latencies_ms, 99)
    print(f"[BENCH] {args.count} cmds -> p50={p50:.2f}ms, p95={p95:.2f}ms, p99={p99:.2f}ms, max={latencies_ms[-1]:.2f}ms")
    if p95 > args.p95_limit_ms:
        print(f"[FAIL] p95 {p95:.2f}ms exceeds SLO {args.p95_limit_ms}ms", file=sys.stderr)
        return 1
    print(f"[OK] SLO passed (p95 <= {args.p95_limit_ms}ms)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
