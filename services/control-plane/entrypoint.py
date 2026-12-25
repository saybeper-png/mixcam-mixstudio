"""Container / local entrypoint supporting optional TLS (wss:// / https://)."""

from __future__ import annotations

import os
import uvicorn

from config import load_settings

if __name__ == "__main__":
    cfg = load_settings()
    kwargs = {
        "host": os.getenv("MIXCAM_HOST", "0.0.0.0"),
        "port": cfg.port,
        "reload": os.getenv("MIXCAM_RELOAD", "false").lower() in ("1", "true", "yes"),
    }
    if cfg.tls_certfile and cfg.tls_keyfile:
        kwargs["ssl_certfile"] = cfg.tls_certfile
        kwargs["ssl_keyfile"] = cfg.tls_keyfile
    uvicorn.run("server:app", **kwargs)
