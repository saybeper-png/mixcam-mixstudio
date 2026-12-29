# MixCam Sports & Board-Games Plugin Registry

Единый реестр лёгких профилей-плагинов (`profiles.json`), благодаря которому **одно ядро MixCam** обслуживает 9 дисциплин без дублирования видеокода:

- **Спорт (`category: "sport"`):** `futsal`, `football`, `basketball`, `volleyball`, `table_tennis`, `tennis`.
- **Настольные игры (`category: "board"`):** `chess`, `checkers` (шашки), `go`.

## API Control Plane
- `GET /api/plugins/sports/profiles` — список всех профилей (с фильтрацией `?category=sport|board`).
- `POST /api/plugins/board/update` — события досок (`chess`, `checkers`, `go`).
- `GET /api/plugins/board/state?game=chess|checkers|go` — текущее состояние всех досок с флагом `auto_pgm_recommended`.
