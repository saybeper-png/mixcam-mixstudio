@echo off
chcp 65001 >nul
title MixCam + MixStudio — Stop Containers

cd /d "%~dp0"

echo Остановка контейнеров MixCam + MixStudio...
where docker >nul 2>&1
if errorlevel 1 (
    echo Docker не найден. Если сервер запущен без Docker, закройте окно START_NO_DOCKER.bat.
    pause
    exit /b 0
)

docker compose down
echo.
echo Готово. Все контейнеры остановлены.
pause
