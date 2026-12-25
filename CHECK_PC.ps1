# MixCam + MixStudio v1.5 — Диагностика ПК (Windows PowerShell)
$ErrorActionPreference = "SilentlyContinue"
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host "  MixCam + MixStudio v1.5 — Диагностика локального ПК" -ForegroundColor Cyan
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host ""

$Port = 8080
if (Test-Path ".env") {
    Get-Content ".env" | ForEach-Object {
        if ($_ -match "^\s*MIXCAM_PORT\s*=\s*(\d+)") { $Port = [int]$Matches[1] }
    }
}

# 1. Python
$py = Get-Command python -ErrorAction SilentlyContinue
if ($py) {
    $pyVer = & python --version 2>&1
    Write-Host "[OK] Python: $pyVer" -ForegroundColor Green
} else {
    Write-Host "[WARN] Python не найден в PATH (нужен только для режима без Docker)" -ForegroundColor Yellow
}

# 2. Docker
$dk = Get-Command docker -ErrorAction SilentlyContinue
if ($dk) {
    $dkVer = & docker --version 2>&1
    docker info >$null 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[OK] Docker Desktop запущен: $dkVer" -ForegroundColor Green
    } else {
        Write-Host "[WARN] Docker установлен ($dkVer), но Engine сейчас не запущен" -ForegroundColor Yellow
    }
} else {
    Write-Host "[WARN] Docker не установлен (используйте START_NO_DOCKER.bat или установите Docker Desktop)" -ForegroundColor Yellow
}

# 3. Free disk space
$driveLetter = (Get-Location).Drive.Name
$disk = Get-PSDrive -Name $driveLetter
if ($disk) {
    $freeGB = [math]::Round($disk.Free / 1GB, 1)
    if ($freeGB -ge 50) {
        Write-Host "[OK] Свободно на диске ${driveLetter}: ${freeGB} ГБ" -ForegroundColor Green
    } elseif ($freeGB -ge 10) {
        Write-Host "[WARN] Свободно на диске ${driveLetter}: ${freeGB} ГБ (для 4x1080p60 лучше >= 50-150 ГБ)" -ForegroundColor Yellow
    } else {
        Write-Host "[FAIL] Мало места на диске ${driveLetter}: ${freeGB} ГБ" -ForegroundColor Red
    }
}

# 4. Port availability
Write-Host ""
Write-Host "Проверка портов:" -ForegroundColor Cyan
$ports = @(
    @{ Port = $Port; Proto = "TCP"; Name = "MixStudio / Scoreboard / WS" },
    @{ Port = 8890; Proto = "UDP"; Name = "MediaMTX SRT ingest" },
    @{ Port = 1935; Proto = "TCP"; Name = "MediaMTX RTMP" },
    @{ Port = 8554; Proto = "TCP"; Name = "MediaMTX RTSP" },
    @{ Port = 8889; Proto = "TCP"; Name = "MediaMTX WebRTC / WHEP" },
    @{ Port = 8189; Proto = "UDP"; Name = "WebRTC ICE UDP" },
    @{ Port = 9997; Proto = "TCP"; Name = "MediaMTX API (loopback)" }
)

foreach ($p in $ports) {
    $busy = $false
    if ($p.Proto -eq "TCP") {
        $conn = Get-NetTCPConnection -LocalPort $p.Port -State Listen -ErrorAction SilentlyContinue
        if ($conn) { $busy = $true }
    } else {
        $conn = Get-NetUDPEndpoint -LocalPort $p.Port -ErrorAction SilentlyContinue
        if ($conn) { $busy = $true }
    }
    if ($busy) {
        Write-Host ("  [ЗАНЯТ] {0}/{1} — {2}" -f $p.Port, $p.Proto, $p.Name) -ForegroundColor Yellow
    } else {
        Write-Host ("  [СВОБОДЕН] {0}/{1} — {2}" -f $p.Port, $p.Proto, $p.Name) -ForegroundColor Green
    }
}

# 5. Local IPv4 for phones
Write-Host ""
Write-Host "Локальные IPv4-адреса ПК (для подключения смартфонов в Wi-Fi):" -ForegroundColor Cyan
$ips = Get-NetIPAddress -AddressFamily IPv4 | Where-Object {
    $_.InterfaceAlias -notmatch "Loopback|vEthernet|WSL|Docker" -and $_.IPAddress -notlike "169.254.*"
}
if ($ips) {
    foreach ($ip in $ips) {
        Write-Host ("  - {0}  ({1})" -f $ip.IPAddress, $ip.InterfaceAlias) -ForegroundColor Green
        Write-Host ("      SRT cam1: srt://{0}:8890?streamid=publish:cam1:publisher:dev-publish-pass" -f $ip.IPAddress) -ForegroundColor Gray
    }
} else {
    Write-Host "  [WARN] Активные Wi-Fi/Ethernet IPv4 не обнаружены." -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Готово. Нажмите Enter для выхода." -ForegroundColor Cyan
Read-Host | Out-Null
