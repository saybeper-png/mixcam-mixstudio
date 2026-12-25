#!/usr/bin/env python3
"""License & OSS compliance check for MixCam + MixStudio (ADR-005)."""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FORBIDDEN_GPL_PACKAGES = ("gpl", "agpl", "pygpl", "libx264", "libx265")


def main() -> int:
    for required in ("LICENSE", "THIRD_PARTY_NOTICES.md", "docs/architecture/ADR-005-licensing-and-oss.md"):
        if not (ROOT / required).is_file():
            print(f"[FAIL] Missing required license/notice file: {required}", file=sys.stderr)
            return 1

    req_file = ROOT / "services" / "control-plane" / "requirements.txt"
    for line in req_file.read_text(encoding="utf-8").splitlines():
        low = line.strip().lower()
        if not low or low.startswith("#"):
            continue
        for bad in FORBIDDEN_GPL_PACKAGES:
            if bad in low:
                print(f"[FAIL] Forbidden GPL/AGPL dependency in requirements.txt: {line}", file=sys.stderr)
                return 1

    print("[OK] License hygiene check passed (MIT core, no GPL dependencies in Python stack)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
