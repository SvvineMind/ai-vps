<#
    watchdog-hosts.ps1 - СТОРОЖ: kill switch в hosts + надзор за TUN. Без брандмауэра.

    Цикл раз в 3 секунды:
      1) hosts: TUN работает -> корпоративные домены разблокированы (они ходят только
         через VPN, см. singbox-tun.json); TUN выключен -> 0.0.0.0 для каждого домена
         (корпоративная программа не может подключиться напрямую НИКОГДА).
         Запись ведётся целиком одной операцией с проверкой результата (урок:
         частичная запись 5 из 7 строк оставляла дыру). Недописанный блок
         дополняется автоматически при следующем цикле.
      2) защита от "TUN пережил апстрим" (причина аварии 2026-12-06): если TUN поднят,
         а socks 127.0.0.1:10808 мёртв (v2rayN закрыт) -> останавливаем задачу ai-vps-tun.

    ВАЖНО: перезапускать TUN сторож НЕ умеет и не должен (урок 2026-12-06:
    самовосстановление превращало любой сбой в "неубиваемый" TUN). TUN
    запускается только вручную кнопкой VPN-ON.cmd. Полное выключение схемы -
    VPN-FIX.cmd (отключает задачи, тогда сторож молчит).
#>
[CmdletBinding()]
param(
    [string]$DomainFile = 'C:\Users\mestr\Documents\AI\AI VPS\client\corporate-domains.txt',
    [int]$IntervalSec = 3,
    [string]$Marker = '# ai-vps corporate guard',
    [string]$LogFile = "$env:TEMP\tunsb\watchdog.log"
)

# Список доменов - из corporate-domains.txt (один источник для сторожа и VPN-FIX).
$Domains = @('claude.ai', 'www.claude.ai', 'a.claude.ai', 'assets.claude.ai',
    'console.claude.ai', 'downloads.claude.ai', 'preview.claude.ai', 'sso.claude.ai',
    'staging.claude.ai', 'status.claude.ai', 'claude.com', 'www.claude.com',
    'code.claude.com', 'api.anthropic.com', 's-cdn.anthropic.com', 'assets-proxy.anthropic.com')
if (Test-Path $DomainFile) {
    $fromFile = @(Get-Content $DomainFile -ErrorAction SilentlyContinue |
        Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' } | ForEach-Object { $_.Trim() })
    if ($fromFile.Count -gt 0) { $Domains = $fromFile }
}

$HostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$MarkerEsc = [regex]::Escape($Marker)

function Test-TunUp {
    [bool](Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -eq 'singbox_tun' -and $_.Status -eq 'Up' })
}

function Test-Blocked {
    @(Get-Content $HostsPath -ErrorAction SilentlyContinue | Where-Object { $_ -match $MarkerEsc }).Count -gt 0
}

function Set-HostsGuard {
    # Пишет hosts ЦЕЛИКОМ одним Set-Content с повторами и проверкой результата.
    param([bool]$Block)
    for ($i = 1; $i -le 5; $i++) {
        try {
            $kept = @(Get-Content $HostsPath -ErrorAction Stop | Where-Object { $_ -notmatch $MarkerEsc })
            if ($Block) {
                $kept += $Marker
                foreach ($d in $Domains) { $kept += ("0.0.0.0 " + $d + " " + $Marker) }
            }
            Set-Content -Path $HostsPath -Value $kept -Encoding ascii -ErrorAction Stop
            $n = @(Get-Content $HostsPath -ErrorAction Stop | Where-Object { $_ -match $MarkerEsc }).Count
            if ($Block) { if ($n -eq (1 + $Domains.Count)) { return $true } }
            else { if ($n -eq 0) { return $true } }
        } catch { Start-Sleep -Seconds 1 }
    }
    return $false
}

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

function Write-Log {
    param([string]$Message)
    "$(Get-Date -Format o) $Message" | Out-File -FilePath $LogFile -Append -Encoding utf8
}

if (-not (Test-Path (Split-Path $LogFile))) { New-Item -ItemType Directory -Path (Split-Path $LogFile) -Force | Out-Null }
Write-Log "watchdog started; domains: $($Domains -join ', ')"

while ($true) {
    $tun = Test-TunUp
    $upstream = Test-Upstream
    $guardCount = @(Get-Content $HostsPath -ErrorAction SilentlyContinue | Where-Object { $_ -match $MarkerEsc }).Count
    $blockedFull = ($guardCount -eq (1 + $Domains.Count))

    # 1) hosts-правило (fail-closed): недописанный блок дополняется, лишний снимается
    if ($tun -and $guardCount -gt 0) {
        if (Set-HostsGuard -Block $false) { Write-Log 'TUN is up - corporate domains unblocked in hosts' }
    } elseif (-not $tun -and -not $blockedFull) {
        if (Set-HostsGuard -Block $true) { Write-Log 'TUN is down - corporate domains BLOCKED in hosts (0.0.0.0)' }
    }

    # 2) TUN не должен пережить свой апстрим
    if ($tun -and -not $upstream) {
        Stop-ScheduledTask -TaskName 'ai-vps-tun' -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
        if (Test-TunUp) {
            Get-Process -Name 'sing-box', 'sing-box-1' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        }
        Write-Log 'FAIL-SAFE: socks 10808 dead while TUN up - stopped ai-vps-tun'
    }

    # Перезапускать TUN сторож не имеет права - только VPN-ON.cmd вручную.
    Start-Sleep -Seconds $IntervalSec
}
