"""Optional Bonjour/mDNS advertiser (`_mixcam._tcp.local.`) for zero-config MixCam discovery."""

from __future__ import annotations

import logging
import socket
from typing import Any

logger = logging.getLogger("mixcam.mdns")


class MdnsAdvertiser:
    def __init__(self, port: int, name: str = "MixStudio") -> None:
        self.port = port
        self.name = name
        self._zc: Any = None
        self._info: Any = None

    def start(self) -> bool:
        try:
            from zeroconf import ServiceInfo, Zeroconf  # type: ignore
        except ImportError:
            logger.info("zeroconf not installed; mDNS advertising disabled")
            return False

        try:
            ip = self._detect_lan_ip()
            if not ip:
                return False
            self._info = ServiceInfo(
                "_mixcam._tcp.local.",
                f"{self.name}._mixcam._tcp.local.",
                addresses=[socket.inet_aton(ip)],
                port=self.port,
                properties={"protocol": "mixcam-control-v0.1"},
            )
            self._zc = Zeroconf()
            self._zc.register_service(self._info)
            logger.info("mDNS registered %s on %s:%s (_mixcam._tcp)", self.name, ip, self.port)
            return True
        except Exception as exc:
            logger.warning("mDNS advertise skipped: %s", exc)
            self.stop()
            return False

    def stop(self) -> None:
        if self._zc is not None and self._info is not None:
            try:
                self._zc.unregister_service(self._info)
            except Exception:
                pass
        if self._zc is not None:
            try:
                self._zc.close()
            except Exception:
                pass
        self._zc = None
        self._info = None

    @staticmethod
    def _detect_lan_ip() -> str | None:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            sock.connect(("8.8.8.8", 80))
            return str(sock.getsockname()[0])
        except Exception:
            try:
                return socket.gethostbyname(socket.gethostname())
            except Exception:
                return None
        finally:
            sock.close()
