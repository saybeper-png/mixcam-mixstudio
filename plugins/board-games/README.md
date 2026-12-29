# MixCam Board-Games Plugin (`board.update`)

Подключаемый модуль для гомогенных трансляций **50 досок шахмат** (FEN/PGN + Stockfish) и **50 досок Го 19×19** (SGF + KataGo) поверх ядра `MixCam Control Plane`.

- **Настольные игры:** **Шахматы** (FEN/PGN + Stockfish), **Шашки** (PDN 8×8 / 10×10 + серия взятий), **Го 19×19** (SGF + KataGo).

## Контракт API
- `POST /api/plugins/board/update` — принять ход (`board_id`, `game`: `chess` | `checkers` | `go`, `notation`, `eval_cp`, `winrate_pct`, `clock_sec`, `ko_fight`).
- `GET /api/plugins/board/state?game=chess|checkers|go` — получить все доски (доски с `auto_pgm_recommended: true` поднимаются вверх).

## Правило Auto-PGM
Ядро автоматически помечает доску для вывода камеры в эфир, если:
- `|Δeval_cp| >= 250` (крупный зевок в шахматах или прорыв/комбинация в шашках),
- `ko_fight == true` (ко-борьба в Го или серия взятий в шашках),
- `clock_sec < 30` (цейтнот).
