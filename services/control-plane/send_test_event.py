#!/usr/bin/env python3
"""CLI helper to send test MixCam Control v0.1 WebSocket commands."""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import ssl
import time
import uuid

import websockets


def build_envelope(msg_type: str, payload: dict, token: str) -> dict:
    return {
        "id": str(uuid.uuid4()),
        "type": msg_type,
        "ts_ms": int(time.time() * 1000),
        "token": token,
        "payload": payload,
    }


async def send_command(ws_url: str, message: dict, token: str, insecure: bool = False) -> None:
    sep = "&" if "?" in ws_url else "?"
    url = ws_url if "token=" in ws_url else f"{ws_url}{sep}token={token}"
    ssl_ctx = None
    if url.startswith("wss://") and insecure:
        ssl_ctx = ssl.create_default_context()
        ssl_ctx.check_hostname = False
        ssl_ctx.verify_mode = ssl.CERT_NONE

    async with websockets.connect(url, ssl=ssl_ctx) as ws:
        # Drain initial sync burst briefly
        for _ in range(4):
            try:
                _ = await asyncio.wait_for(ws.recv(), timeout=0.15)
            except asyncio.TimeoutError:
                break

        await ws.send(json.dumps(message, ensure_ascii=False))
        print("SENT:", json.dumps(message, ensure_ascii=False))

        for _ in range(3):
            try:
                reply = await asyncio.wait_for(ws.recv(), timeout=1.0)
                print("RECV:", reply)
            except asyncio.TimeoutError:
                break


def main() -> None:
    parser = argparse.ArgumentParser(description="Send test MixCam Control v0.1 events")
    parser.add_argument("--url", default="ws://localhost:8080/ws/v1", help="WebSocket URL")
    parser.add_argument("--token", default=os.getenv("MIXCAM_AUTH_TOKEN", "dev-secret-token"))
    parser.add_argument("--insecure", action="store_true", help="Skip TLS cert verification for local dev CA")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_score = sub.add_parser("score", help="Send score.update")
    p_score.add_argument("--home-name", default="МИКА")
    p_score.add_argument("--away-name", default="АРСЕНАЛ")
    p_score.add_argument("--home", type=int, required=True)
    p_score.add_argument("--away", type=int, required=True)
    p_score.add_argument("--home-fouls", type=int, default=0)
    p_score.add_argument("--away-fouls", type=int, default=0)
    p_score.add_argument("--period", type=int, default=1)
    p_score.add_argument("--clock", default="12:44")
    p_score.add_argument("--source", choices=["manual", "ocr", "sheets"], default="manual")
    p_score.add_argument("--conf", type=float, default=1.0)

    p_tally = sub.add_parser("tally", help="Send tally.set")
    p_tally.add_argument("--slot", type=int, default=2)
    p_tally.add_argument("--state", choices=["OFF", "PVW", "PGM"], default="PGM")
    p_tally.add_argument("--lock-oled", action="store_true")

    p_replay = sub.add_parser("replay", help="Send replay.trigger")
    p_replay.add_argument("--slot", type=int, default=2)
    p_replay.add_argument("--window", type=int, default=12)
    p_replay.add_argument("--tag", choices=["GOAL", "SAVE", "FOUL", "TIMEOUT", "HIGHLIGHT"], default="GOAL")
    p_replay.add_argument("--aspect", choices=["16:9", "9:16"], default="16:9")

    p_scene = sub.add_parser("scene", help="Send scene.switch")
    p_scene.add_argument("--scene-id", default="cam2_main")
    p_scene.add_argument("--transition", choices=["CUT", "MIX", "STINGER"], default="MIX")
    p_scene.add_argument("--dur", type=int, default=500)

    p_mark = sub.add_parser("mark", help="Send event.mark")
    p_mark.add_argument("--match-id", default="futsal_pilot_01")
    p_mark.add_argument("--tag", choices=["GOAL", "SAVE", "FOUL", "TIMEOUT", "HIGHLIGHT", "SUB", "CARD", "START", "END"], default="FOUL")
    p_mark.add_argument("--slot", type=int, default=2)
    p_mark.add_argument("--clock", default="12:44")
    p_mark.add_argument("--period", type=int, default=1)
    p_mark.add_argument("--note", default="")

    args = parser.parse_args()

    if args.cmd == "score":
        mins, secs = map(int, args.clock.split(":"))
        msg = build_envelope("score.update", {
            "home_name": args.home_name,
            "away_name": args.away_name,
            "home": args.home,
            "away": args.away,
            "home_fouls": args.home_fouls,
            "away_fouls": args.away_fouls,
            "period": args.period,
            "clock": args.clock,
            "clock_sec": mins * 60 + secs,
            "clock_running": True,
            "source": args.source,
            "conf": args.conf,
        }, args.token)
    elif args.cmd == "tally":
        msg = build_envelope("tally.set", {
            "slot": args.slot,
            "state": args.state,
            "lock_oled": args.lock_oled,
        }, args.token)
    elif args.cmd == "replay":
        msg = build_envelope("replay.trigger", {
            "slot": args.slot,
            "window_sec": args.window,
            "aspect": args.aspect,
            "tag": args.tag,
            "auto_export_clip": True,
        }, args.token)
    elif args.cmd == "mark":
        mins, secs = map(int, args.clock.split(":"))
        msg = build_envelope("event.mark", {
            "match_id": args.match_id,
            "tag": args.tag,
            "slot": args.slot,
            "clock": args.clock,
            "clock_sec": mins * 60 + secs,
            "period": args.period,
            "note": args.note,
            "source": "manual",
        }, args.token)
    else:
        msg = build_envelope("scene.switch", {
            "scene_id": args.scene_id,
            "transition": args.transition,
            "dur_ms": args.dur,
        }, args.token)

    asyncio.run(send_command(args.url, msg, args.token, insecure=args.insecure))


if __name__ == "__main__":
    main()
