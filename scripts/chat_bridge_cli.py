#!/usr/bin/env python3
"""Push live viewer comments from YouTube / VK / Telegram / manual CLI into MixStudio.

Usage:
  python scripts/chat_bridge_cli.py --url http://127.0.0.1:8080 --token dev-secret-token \
      --platform youtube --author "@fan" --text "Гоооол!"
"""
import argparse
import json
import urllib.request


def main() -> int:
    ap = argparse.ArgumentParser(description="Push a viewer comment into MixStudio /api/chat/ingest")
    ap.add_argument("--url", default="http://127.0.0.1:8080", help="Control Plane base URL")
    ap.add_argument("--token", default="dev-secret-token", help="Bearer token")
    ap.add_argument("--platform", default="youtube", choices=["youtube", "vk", "telegram", "manual"])
    ap.add_argument("--author", required=True, help="Viewer display name / @handle")
    ap.add_argument("--text", required=True, help="Comment text")
    args = ap.parse_args()

    payload = json.dumps({
        "platform": args.platform,
        "author": args.author,
        "text": args.text,
    }).encode("utf-8")

    req = urllib.request.Request(
        f"{args.url.rstrip('/')}/api/chat/ingest",
        data=payload,
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {args.token}",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=5) as resp:
        print(resp.read().decode("utf-8"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
