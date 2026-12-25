@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion
title MixCam + MixStudio v1.5 — No-Docker Python Launcher

cd /d "%~dp0"

echo ========================================================
echo   MixCam + MixStudio v1.5 — Запуск без Docker (Python)
echo ========================================================
echo.

where python >nul 2>&1
if errorlevel 1 (
    echo [ОШИБКА] Python не найден в PATH.
    echo Установите Python 3.11+ с галочкой "Add python.exe to PATH".
    pause
    exit /b 1
)

set "PORT=8080"
set "TLS_CERT="
if exist ".env" (
    for /f "usebackq eol=# tokens=1,* delims==" %%A in (".env") do (
        set "K=%%A"
        set "V=%%B"
        if /i "!K!"=="MIXCAM_PORT" if not "!V!"=="" set "PORT=!V!"
        if /i "!K!"=="MIXCAM_TLS_CERTFILE" set "TLS_CERT=!V!"
    )
)

set "SCHEME=http"
set "WS_SCHEME=ws"
if not "!TLS_CERT!"=="" (
    set "SCHEME=https"
    set "WS_SCHEME=wss"
)

set "VENV_DIR=%~dp0services\control-plane\.venv"
if not exist "%VENV_DIR%\Scripts\python.exe" (
    echo [1/3] Создание виртуального окружения .venv...
    python -m venv "%VENV_DIR%"
    if errorlevel 1 (
        echo [ОШИБКА] Не удалось создать .venv.
        pause
        exit /b 1
    )
)

echo [2/3] Проверка и установка зависимостей...
"%VENV_DIR%\Scripts\python.exe" -m pip install --quiet -r "%~dp0services\control-plane\requirements.txt"
if errorlevel 1 (
    echo [ОШИБКА] Не удалось установить зависимости из requirements.txt.
    pause
    exit /b 1
)

echo.
echo [3/3] Запуск Control Plane на порту !PORT!...
echo   Пульт MixStudio:  !SCHEME!://localhost:!PORT!/studio
echo   HTML5-табло:      !SCHEME!://localhost:!PORT!/scoreboard?token=^<viewer_token^>
echo   WebSocket API:    !WS_SCHEME!://localhost:!PORT!/ws/v1
echo   Примечание:       Токен берётся из .env (в консоль не выводится).
echo   Примечание:       В режиме без Docker медиа-сервер MediaMTX (SRT) запускается отдельно.
echo.

start "" "!SCHEME!://localhost:!PORT!/studio"
cd /d "%~dp0services\control-plane"
"%VENV_DIR%\Scripts\python.exe" entrypoint.py
pause
