"""Reference MixCam Board-Games Plugin (Chess 50 / Go 50).

Sends lightweight board.update events (~100-150 bytes/move) to the MixCam Control Plane
instead of streaming 50 heavy video feeds over Wi-Fi.
"""

from __future__ import annotations

import json
import urllib.request
from typing import Any


def send_board_update(
    base_url: str,
    board_id: str,
    game: str,
    notation: str,
    eval_cp: float = 0.0,
    winrate_pct: float = 50.0,
    clock_sec: float = 300.0,
    ko_fight: bool = False,
) -> dict[str, Any]:
    body = json.dumps(
        {
            "board_id": board_id,
            "game": game,
            "notation": notation,
            "eval_cp": eval_cp,
            "winrate_pct": winrate_pct,
            "clock_sec": clock_sec,
            "ko_fight": ko_fight,
        }
    ).encode("utf-8")
    req = urllib.request.Request(
        url=f"{base_url.rstrip('/')}/api/plugins/board/update",
        data=body,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=3) as resp:
        return json.loads(resp.read().decode("utf-8"))
