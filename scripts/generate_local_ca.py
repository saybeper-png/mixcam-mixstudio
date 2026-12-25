#!/usr/bin/env python3
"""Generate a local LAN CA and server TLS certificate (with IP SAN) for wss://<lan-ip>:8443/ws/v1.

Requires `openssl` in PATH. Output is placed in ./certs/ (gitignored).
"""

from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CERTS_DIR = ROOT / "certs"


def run(cmd: list[str]) -> None:
    subprocess.run(cmd, check=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate local LAN TLS CA + server cert")
    parser.add_argument("--ip", default="192.168.50.10", help="Static LAN IPv4 of Control Plane host")
    parser.add_argument("--days", type=int, default=365)
    args = parser.parse_args()

    openssl_bin = shutil.which("openssl")
    if not openssl_bin:
        git_openssl = Path(r"C:\Program Files\Git\usr\bin\openssl.exe")
        if git_openssl.is_file():
            openssl_bin = str(git_openssl)
    if not openssl_bin:
        print("[ERR] openssl not found in PATH. Install OpenSSL or Git for Windows (which bundles openssl).", file=sys.stderr)
        return 1

    CERTS_DIR.mkdir(parents=True, exist_ok=True)
    ca_key = CERTS_DIR / "mixcam-ca.key"
    ca_crt = CERTS_DIR / "mixcam-ca.crt"
    srv_key = CERTS_DIR / "server.key"
    srv_csr = CERTS_DIR / "server.csr"
    srv_crt = CERTS_DIR / "server.crt"
    ext_file = CERTS_DIR / "server_ext.cnf"

    if not ca_key.is_file() or not ca_crt.is_file():
        run([openssl_bin, "genrsa", "-out", str(ca_key), "4096"])
        run([
            openssl_bin, "req", "-x509", "-new", "-nodes",
            "-key", str(ca_key), "-sha256", "-days", str(args.days * 3),
            "-subj", "/CN=MixCam-LAN-Local-CA/O=MixCam",
            "-out", str(ca_crt),
        ])

    ext_file.write_text(
        "\n".join([
            "authorityKeyIdentifier=keyid,issuer",
            "basicConstraints=CA:FALSE",
            "keyUsage = digitalSignature, keyEncipherment",
            "extendedKeyUsage = serverAuth",
            f"subjectAltName = IP:127.0.0.1,IP:{args.ip},DNS:localhost",
        ]),
        encoding="utf-8",
    )

    run([openssl_bin, "genrsa", "-out", str(srv_key), "2048"])
    run([openssl_bin, "req", "-new", "-key", str(srv_key), "-subj", f"/CN={args.ip}/O=MixCam", "-out", str(srv_csr)])
    run([
        openssl_bin, "x509", "-req", "-in", str(srv_csr),
        "-CA", str(ca_crt), "-CAkey", str(ca_key), "-CAcreateserial",
        "-out", str(srv_crt), "-days", str(args.days), "-sha256",
        "-extfile", str(ext_file),
    ])
    srv_csr.unlink(missing_ok=True)
    ext_file.unlink(missing_ok=True)

    print(f"[OK] Generated local CA ({ca_crt}) and server cert ({srv_crt}) for 127.0.0.1 + {args.ip}")
    print("Set in .env: MIXCAM_PORT=8443, MIXCAM_TLS_CERTFILE=certs/server.crt, MIXCAM_TLS_KEYFILE=certs/server.key")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
