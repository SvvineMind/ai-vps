<#
    tun-start.ps1 - ОДНОРАЗОВЫЙ запуск sing-box TUN с проверкой апстрима.
    Запускается задачей планировщика 'ai-vps-tun' (при входе в систему и вручную).

    Правило безопасности (уроки аварий 2026-12-06): TUN НЕ запускается, пока не
    отвечает socks 127.0.0.1:10808 (работающий v2rayN). Ждём до 120 секунд; если
    не дождались - выходим, ничего не запуская (корпоративные домены в это время
    блокирует сторож в hosts - fail-closed). Никакого цикла перезапуска:
    скрипт запускает sing-box ОДИН раз и завершается; сторож умеет только
    ОСТАНАВЛИВАТЬ TUN, а запускать его вправе только кнопка VPN-ON.cmd.

    Выключить схему навсегда: VPN-FIX.cmd на рабочем столе (отключает задачи).
#>
[CmdletBinding()]
param(
    [string]$BinDir = 'C:\Users\mestr\Downloads\v2rayN-windows-64\v2rayN-windows-64\bin\sing_box',
    [string]$Config = 'C:\Users\mestr\Documents\AI\AI VPS\client\singbox-tun.json',
    [int]$WaitSec = 120,
    [string]$LogFile = "$env:TEMP\tunsb\tun-start.log"
)
$ErrorActionPreference = 'Continue'

function Test-Upstream {
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $ar = $c.BeginConnect('127.0.0.1', 10808, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne(700)
        $res = $ok -and $c.Connected
        $c.Close()
        return $res
    } catch { return $false }
}

if (-not (Test-Path (Split-Path $LogFile))) { New-Item -ItemType Directory -Path (Split-Path $LogFile) -Force | Out-Null }
function Write-Log { param([string]$m) "$(Get-Date -Format o) $m" | Out-File -FilePath $LogFile -Append -Encoding utf8 }

$sb = $null
foreach ($n in 'sing-box.exe', 'sing-box-1.exe') {
    $p = Join-Path $BinDir $n
    if (Test-Path $p) { $sb = $p; break }
}
if (-not $sb) { Write-Log "sing-box binary not found in $BinDir - exit"; exit 1 }

Write-Log "waiting for socks 127.0.0.1:10808 (up to ${WaitSec}s)..."
$deadline = (Get-Date).AddSeconds($WaitSec)
while (-not (Test-Upstream)) {
    if ((Get-Date) -gt $deadline) { Write-Log 'upstream never appeared - TUN NOT started'; exit 1 }
    Start-Sleep -Seconds 2
}
Write-Log "upstream alive - starting TUN via $sb"
& $sb run -c $Config 2>&1 | Out-File -FilePath $LogFile -Append -Encoding utf8
Write-Log "sing-box exited (code $LASTEXITCODE) - task ends; watchdog decides what is next"
