# Документация проекта MixCam + MixStudio

## Архитектурные решения (Single Source of Truth)
- [`architecture/ADR-001-baseline-decisions.md`](architecture/ADR-001-baseline-decisions.md) — единые решения, устраняющие расхождения между 4 PDF (WS `/ws/v1`, стек FastAPI → Go, RBAC, Android API 30+, OCR 0.90/0.85, TTL, битрейты, пути `mobile-starters/`).
- [`architecture/ADR-002-tls-and-lan-auth.md`](architecture/ADR-002-tls-and-lan-auth.md) — локальный LAN CA (`wss://`), защита WS/REST/MediaMTX и разделение токенов.
- [`architecture/ADR-003-replay-buffer-and-media.md`](architecture/ADR-003-replay-buffer-and-media.md) — архитектура кольцевого буфера повторов, бюджет диска и интерфейсы `ITransport`/`IEncoder`.
- [`architecture/ADR-004-failover-and-sqlite.md`](architecture/ADR-004-failover-and-sqlite.md) — персистентность SQLite WAL, идемпотентность и авто-failover `>3 с`.
- [`architecture/ADR-005-licensing-and-oss.md`](architecture/ADR-005-licensing-and-oss.md) — границы лицензий MIT / MPL-2.0 / LGPL-2.1+ / NDI 6.x.
- [`legal/CONSENT_AMENDMENTS.md`](legal/CONSENT_AMENDMENTS.md) — юридический чек-лист к форме согласия родителей (п. 10, TTL, отзыв/удаление).

## Сопутствующие PDF-документы
Печатные PDF-документы хранятся отдельно (в релизах GitHub или в общем диске команды):

| Файл | Назначение | Объём |
|---|---|---|
| `TZ_MixCam_MixStudio_v1.5.pdf` | Полное техническое задание v1.5 | 15 стр. |
| `MixCam_MixStudio_Stage0_Pilot_Pack.pdf` | Пакет Этапа 0 и пилота для клуба | 11 стр. |
| `MixCam_MixStudio_Executive_OnePager.pdf` | Одностраничный питч для клуба / партнёра / инвестора | 1 стр. |
| `MixCam_Local_PC_Setup_Guide.pdf` | Руководство по запуску на локальном ПК (лежит в корне пакета) | 3 стр. |

См. также:
- [`FIRST_RUN.md`](FIRST_RUN.md) — пошаговый запуск и локальная проверка CI.
- [`tests/README.md`](tests/README.md) — методика 90-минутного термотеста Tier 1/2 и контракт WS.
