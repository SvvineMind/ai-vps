<#
    tun-start.ps1 - ОДНОРАЗОВЫЙ запуск sing-box TUN с проверкой апстрима.
    Запускается задачей планировщика 'ai-vps-tun' - и только вручную, кнопкой VPN-ON.

    Правило безопасности (уроки аварий 2026-12-06): TUN НЕ запускается, пока не
    отвечает socks 127.0.0.1:10808 (работающий v2rayN). Ждём до 120 секунд; если
    не дождались - выходим, ничего не запуская (корпоративные домены в это время
    блокирует сторож в hosts - fail-closed). Никакого цикла перезапуска:
    скрипт запускает sing-box ОДИН раз и завершается; сторож умеет только
    ОСТАНАВЛИВАТЬ TUN, а запускать его вправе только кнопка VPN-ON.

    Лог: %TEMP%\tunsb\tun-start.log - текущая сессия, tun-start.prev.log - прошлая
    (крупнее KeepLogMB - остаётся только её хвост). Вывод sing-box пишет в файл сам
    cmd (>> 2>&1): конвейер PowerShell резал строки по ~119 символов, и искать
    в логе по пути/домену было невозможно.
    Отладочный уровень лога на ОДНУ сессию: файл %TEMP%\tunsb\debug-next.flag
    (создать перед VPN-ON; после старта сессии снимается сам).

    Выключить схему навсегда: кнопка VPN-FIX (отключает задачи).
#>
[CmdletBinding()]
param(
    [string]$BinDir = 'C:\Users\mestr\Downloads\v2rayN-windows-64\v2rayN-windows-64\bin\sing_box',
    [string]$Config = 'C:\Users\mestr\Documents\AI\AI VPS\client\singbox-tun.json',
    [int]$WaitSec = 120,
    [string]$LogFile = "$env:TEMP\tunsb\tun-start.log",
    [int]$KeepLogMB = 40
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

function Save-PrevLog {
    # Лог прошлой сессии -> .prev.log. Если крупнее лимита - только хвост (последние
    # MaxBytes, с начала целой строки): для разбора аварии важно последнее, а не первое.
    param([string]$From, [string]$To, [long]$MaxBytes)
    $len = (Get-Item $From).Length
    if ($len -le $MaxBytes) { Move-Item $From $To -Force; return }
    $fs = [System.IO.File]::Open($From, 'Open', 'Read', 'ReadWrite')
    $buf = New-Object byte[] $MaxBytes
    $n = 0
    try {
        [void]$fs.Seek(-$MaxBytes, 'End')
        while ($n -lt $MaxBytes) { $k = $fs.Read($buf, $n, $MaxBytes - $n); if ($k -le 0) { break }; $n += $k }
    } finally { $fs.Close() }
    $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $n)
    $i = $text.IndexOf("`n")
    if ($i -ge 0) { $text = $text.Substring($i + 1) }
    [System.IO.File]::WriteAllText($To, $text, (New-Object System.Text.UTF8Encoding $false))
    Remove-Item $From -Force
}

# Ротация на старте каждой сессии: держим две - текущую и предыдущую.
$prevLog = $LogFile -replace '\.log$', '.prev.log'
if (Test-Path $LogFile) {
    try { Save-PrevLog $LogFile $prevLog ($KeepLogMB * 1MB) } catch { Write-Log "log rotation skipped: $($_.Exception.Message)" }
}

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

# Отладочный уровень лога на ОДНУ сессию: флаг debug-next.flag (ставит агент или меню
# трея). Временный конфиг - копия основного с level=debug; второй -c конфиг sing-box
# не подхватывает, поэтому копия. Флаг снимается здесь же - ровно одна сессия.
$useCfg = $Config
$flag = Join-Path (Split-Path $LogFile) 'debug-next.flag'
if (Test-Path $flag) {
    Remove-Item $flag -Force -ErrorAction SilentlyContinue
    $dbg = Join-Path (Split-Path $LogFile) 'singbox-tun.debug.json'
    try {
        $raw = [System.IO.File]::ReadAllText($Config)
        $new = $raw -replace '("level"\s*:\s*)"[a-z]+"', '${1}"debug"'
        if ($new -ne $raw) {
            [System.IO.File]::WriteAllText($dbg, $new, (New-Object System.Text.UTF8Encoding $false))
            & $sb check -c $dbg 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { $useCfg = $dbg; Write-Log 'DEBUG session: log level = debug (one session only; config singbox-tun.debug.json)' }
            else { Write-Log 'debug config check failed - starting with normal config' }
        }
    } catch { Write-Log "debug config error: $($_.Exception.Message)" }
}

Write-Log "upstream alive - starting TUN via $sb (config: $useCfg)"
# Вывод sing-box пишет в файл сам cmd (>> 2>&1) - без конвейера PowerShell.
try {
    $cmdLine = '/d /c ""{0}" run -c "{1}" >> "{2}" 2>&1"' -f $sb, $useCfg, $LogFile
    $proc = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') -ArgumentList $cmdLine -WindowStyle Hidden -PassThru -ErrorAction Stop
} catch { Write-Log "FAILED to start sing-box: $($_.Exception.Message)"; exit 1 }
$null = $proc.Handle
$proc.WaitForExit()
Write-Log "sing-box exited (code $($proc.ExitCode)) - task ends; watchdog decides what is next"
