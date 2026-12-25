#!/usr/bin/env python3
"""90-minute Tier 1 / Tier 2 Thermal Test CSV Analyzer (Stage 0 Section 2.3).

Reads CSV telemetry exported from `/api/telemetry/export.csv` or device logs and
grades a device against Stage 0 criteria:
- Tier 1: FPS drop <0.2%, T_max <=42C, battery drain <=35%, chirp drift <=1 frame
- Tier 2: FPS drop <1.0%, T_max <=45C, battery drain <=55%, chirp drift <=2 frames
- Reject: anything worse
"""

from __future__ import annotations

import argparse
import csv
import sys
from pathlib import Path


def analyze_csv(csv_path: Path, chirp_drift_frames: float = 0.0, fmp4_ok: bool = True) -> dict:
    with csv_path.open("r", encoding="utf-8", newline="") as f:
        rows = list(csv.DictReader(f))
    if not rows:
        raise ValueError(f"Empty CSV: {csv_path}")

    fps_vals = [float(r["fps_avg"]) for r in rows]
    drop_vals = [float(r["fps_drop"]) for r in rows if r.get("fps_drop") not in (None, "")]
    temp_vals = [float(r["temp_c"]) for r in rows]
    bat_vals = [float(r["bat_pct"]) for r in rows]
    ts_vals = [int(r["ts_ms"]) for r in rows]

    duration_min = max(0.0, (ts_vals[-1] - ts_vals[0]) / 60000.0)
    fps_drop_max = max(drop_vals) if drop_vals else 0.0
    temp_max = max(temp_vals)
    bat_drain = max(0.0, bat_vals[0] - bat_vals[-1])
    min_fps = min(fps_vals)

    abs_drift = abs(chirp_drift_frames)
    if (
        fmp4_ok
        and fps_drop_max < 0.2
        and min_fps >= 59.0
        and temp_max <= 42.0
        and bat_drain <= 35.0
        and abs_drift <= 1.0
    ):
        tier = "tier1"
    elif (
        fmp4_ok
        and fps_drop_max < 1.0
        and temp_max <= 45.0
        and bat_drain <= 55.0
        and abs_drift <= 2.0
    ):
        tier = "tier2"
    else:
        tier = "reject"

    return {
        "samples": len(rows),
        "duration_min": round(duration_min, 2),
        "fps_min": round(min_fps, 2),
        "fps_drop_max_pct": round(fps_drop_max, 3),
        "temp_max_c": round(temp_max, 2),
        "battery_drain_pct": round(bat_drain, 2),
        "chirp_drift_frames": chirp_drift_frames,
        "fmp4_ok": fmp4_ok,
        "tier": tier,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Analyze 90-min thermal test CSV")
    parser.add_argument("csv_path", type=Path)
    parser.add_argument("--chirp-drift", type=float, default=0.4, help="Measured T=0..T=90 drift in frames")
    parser.add_argument("--fmp4-failed", action="store_true", help="Mark crash-safe fMP4 check as failed")
    parser.add_argument("--assert-tier", choices=["tier1", "tier2", "reject"], default=None)
    args = parser.parse_args()

    res = analyze_csv(args.csv_path, chirp_drift_frames=args.chirp_drift, fmp4_ok=not args.fmp4_failed)
    print(res)
    if args.assert_tier and res["tier"] != args.assert_tier:
        print(f"[FAIL] Expected tier={args.assert_tier}, got {res['tier']}", file=sys.stderr)
        return 1
    print(f"[OK] Device graded as: {res['tier']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
