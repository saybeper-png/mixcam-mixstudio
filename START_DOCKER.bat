@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion
title MixCam + MixStudio v1.5 — Docker Launcher

cd /d "%~dp0"

echo ========================================================
echo   MixCam + MixStudio v1.5 — Запуск через Docker Desktop
echo ========================================================
echo.

where docker >nul 2>&1
if errorlevel 1 (
    echo [ОШИБКА] Docker не найден в PATH.
    echo Установите Docker Desktop или запустите START_NO_DOCKER.bat.
    pause
    exit /b 1
)

docker info >nul 2>&1
if errorlevel 1 (
    echo [INFO] Docker Engine не запущен. Пробую запустить Docker Desktop автоматически...
    set "DD_EXE="
    if exist "C:\Program Files\Docker\Docker\Docker Desktop.exe" set "DD_EXE=C:\Program Files\Docker\Docker\Docker Desktop.exe"
    if "!DD_EXE!"=="" if exist "%LOCALAPPDATA%\Programs\Docker\Docker\Docker Desktop.exe" set "DD_EXE=%LOCALAPPDATA%\Programs\Docker\Docker\Docker Desktop.exe"

    if "!DD_EXE!"=="" (
        echo [ОШИБКА] Docker Desktop.exe не найден. Запустите Docker вручную.
        pause
        exit /b 1
    )

    start "" "!DD_EXE!"
    set /a WAIT_COUNT=0
    :WAIT_DOCKER
    set /a WAIT_COUNT+=1
    if !WAIT_COUNT! GTR 30 (
        echo.
        echo [ОШИБКА] Docker Engine не ответил за 90 секунд.
        echo Проверьте статус Docker Desktop / WSL2 и повторите запуск.
        pause
        exit /b 1
    )
    <nul set /p=.
    timeout /t 3 /nobreak >nul
    docker info >nul 2>&1
    if errorlevel 1 goto WAIT_DOCKER
    echo.
    echo [OK] Docker Engine готов!
    echo.
)

set "PORT=8080"
set "AUTH_TOK=dev-secret-token"
set "TLS_CERT="
if exist ".env" (
    for /f "usebackq eol=# tokens=1,* delims==" %%A in (".env") do (
        set "K=%%A"
        set "V=%%B"
        if /i "!K!"=="MIXCAM_PORT" if not "!V!"=="" set "PORT=!V!"
        if /i "!K!"=="MIXCAM_AUTH_TOKEN" set "AUTH_TOK=!V!"
        if /i "!K!"=="MIXCAM_TLS_CERTFILE" set "TLS_CERT=!V!"
    )
)

set "SCHEME=http"
set "WS_SCHEME=ws"
if not "!TLS_CERT!"=="" (
    set "SCHEME=https"
    set "WS_SCHEME=wss"
)

if /i "!AUTH_TOK!"=="dev-secret-token" (
    echo [ВНИМАНИЕ] В .env используется dev-secret-token. Замените его перед матчем!
    echo.
)

echo [1/3] Сборка и запуск контейнеров (MediaMTX + Control Plane)...
docker compose up -d --build
if errorlevel 1 (
    echo [ОШИБКА] Не удалось запустить docker compose. Проверьте логи выше.
    pause
    exit /b 1
)

echo.
echo [2/3] Определение локального IP-адреса ПК (для смартфонов)...
set "LAN_IP=127.0.0.1"
for /f "tokens=*" %%I in ('powershell -NoProfile -Command "(Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.InterfaceAlias -notmatch 'Loopback|vEthernet|WSL|Docker' -and $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1 -ExpandProperty IPAddress)" 2^>nul') do (
    set "LAN_IP=%%I"
)

echo.
echo [3/3] Готово! Откройте в браузере или OBS:
echo   Пульт MixStudio:  !SCHEME!://localhost:!PORT!/studio
echo   HTML5-табло:      !SCHEME!://localhost:!PORT!/scoreboard?token=^<viewer_token^>
echo   Health-check:     !SCHEME!://localhost:!PORT!/health
echo   WebSocket API:    !WS_SCHEME!://!LAN_IP!:!PORT!/ws/v1
echo   SRT для камер:    srt://!LAN_IP!:8890?streamid=publish:cam1:publisher:dev-publish-pass
echo.
echo Для остановки запустите STOP_ALL.bat.
echo.

timeout /t 2 /nobreak >nul
start "" "!SCHEME!://localhost:!PORT!/studio"
pause
