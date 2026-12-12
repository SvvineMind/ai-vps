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
         Короткий провал выдерживаем (FailGraceChecks проверок подряд, ~30 с): перезапуск
         ядра v2rayN при смене профиля длится секунды, а 8 декабря в 10:12 fail-safe погасил
         рабочую сессию из-за такого провала. Всё время провала домены всё равно закрыты
         (TUN ведёт их в мёртвый socks) - выдержка ничего не открывает.
      3) контроль IPv6 (раз в ~30 с, только запись в лог): TUN захватывает только IPv4;
         появись глобальный IPv6 - Codex под TUN уйдёт мимо туннеля с реального адреса.

    Ключ -Probe: одно измерение состояния на экран (для проверки правок сторожа) -
    без записей в hosts и без остановки задач.

    ВАЖНО: перезапускать TUN сторож НЕ умеет и не должен (урок 2026-12-06:
    самовосстановление превращало любой сбой в "неубиваемый" TUN). TUN
    запускается только вручную кнопкой VPN-ON. Полное выключение схемы -
    VPN-FIX (отключает задачи, тогда сторож молчит).
#>
[CmdletBinding()]
param(
    [string]$DomainFile = 'C:\Users\mestr\Documents\AI\AI VPS\client\corporate-domains.txt',
    [int]$IntervalSec = 3,
    [string]$Marker = '# ai-vps corporate guard',
    [string]$LogFile = "$env:TEMP\\tunsb\\watchdog.log",
    [int]$FailGraceChecks = 10,
    [switch]$Probe
)

# Список доменов - из corporate-domains.txt (один источник для сторожа и VPN-FIX).
$Domains = @('claude.ai', 'www.claude.ai', 'a.claude.ai', 'assets.claude.ai',
    'console.claude.ai', 'downloads.claude.ai', 'preview.claude.ai', 'sso.claude.ai',
    'staging.claude.ai', 'status.claude.ai', 'claude.com', 'www.claude.com',
    'code.claude.com', 'api.anthropic.com', 's-cdn.anthropic.com', 'assets-proxy.anthropic.com',
    'mail.proton.me', 'account.proton.me',
    'proton.me', 'www.proton.me', 'protonmail.com', 'www.protonmail.com', 'pm.me', 'www.pm.me',
    'withpersona.com', 'inquiry.withpersona.com', 'app.withpersona.com', 'cdn.withpersona.com',
    'sdk.withpersona.com', 'miniapp.withpersona.com', 't.withpersona.com',
    'webrtc-consumer.withpersona.com', 'webrtc-stun.withpersona.com',
    'docs.withpersona.com', 'status.withpersona.com',
    'chatgpt.com', 'www.chatgpt.com', 'chat.com', 'searchgpt.com', 'ai.com',
    'openai.com', 'www.openai.com', 'chat.openai.com', 'platform.openai.com',
    'auth.openai.com', 'oaistatic.com', 'oaiusercontent.com', 'oaistatsig.com')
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

function Test-GlobalIpv6 {
    # Глобальный IPv6 доступен машине: маршрут ::/0 или адрес 2000::/3 (не Teredo
    # 2001:0::/32 и не ULA fd00::/8). Сеть не трогаем - только спрашиваем.
    $r = @(Get-NetRoute -AddressFamily IPv6 -ErrorAction SilentlyContinue |
        Where-Object { $_.DestinationPrefix -eq '::/0' })
    if ($r.Count -gt 0) { return $true }
    $a = @(Get-NetIPAddress -AddressFamily IPv6 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -match '^[23][0-9a-f]{3}:' -and $_.IPAddress -notmatch '^2001:0+:' -and $_.PrefixOrigin -ne 'WellKnown' })
    return ($a.Count -gt 0)
}

function Write-Log {
    param([string]$Message)
    "$(Get-Date -Format o) $Message" | Out-File -FilePath $LogFile -Append -Encoding utf8
}

if (-not (Test-Path (Split-Path $LogFile))) { New-Item -ItemType Directory -Path (Split-Path $LogFile) -Force | Out-Null }
if (-not $Probe) { Write-Log "watchdog started; domains: $($Domains -join ', '); fail-safe grace: $FailGraceChecks checks" }

$upstreamFails = 0   # сколько проверок ПОДРЯД socks мёртв при поднятом TUN
$loop = 0
$ipv6Warned = $false

while ($true) {
    $loop++
    $tun = Test-TunUp
    $upstream = Test-Upstream
    $guardCount = @(Get-Content $HostsPath -ErrorAction SilentlyContinue | Where-Object { $_ -match $MarkerEsc }).Count
    $blockedFull = ($guardCount -eq (1 + $Domains.Count))

    if ($Probe) {
        "tun=$tun upstream=$upstream hostsGuard=$guardCount/$($Domains.Count + 1) ipv6=$(Test-GlobalIpv6) graceChecks=$FailGraceChecks"
        exit 0
    }

    # 1) hosts-правило (fail-closed): недописанный блок дополняется, лишний снимается
    if ($tun -and $guardCount -gt 0) {
        if (Set-HostsGuard -Block $false) { Write-Log 'TUN is up - corporate domains unblocked in hosts' }
    } elseif (-not $tun -and -not $blockedFull) {
        if (Set-HostsGuard -Block $true) { Write-Log 'TUN is down - corporate domains BLOCKED in hosts (0.0.0.0)' }
    }

    # 2) TUN не должен пережить свой апстрим - но короткий провал выдерживаем: гасим
    #    только после $FailGraceChecks проверок ПОДРЯД (~30 с).
    if ($tun -and -not $upstream) {
        $upstreamFails++
        if ($upstreamFails -eq 1) { Write-Log "socks 10808 dead while TUN up - waiting $($FailGraceChecks * $IntervalSec) s before fail-safe" }
        if ($upstreamFails -ge $FailGraceChecks) {
            Stop-ScheduledTask -TaskName 'ai-vps-tun' -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 1
            if (Test-TunUp) {
                Get-Process -Name 'sing-box', 'sing-box-1' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            }
            Write-Log "FAIL-SAFE: socks 10808 dead $upstreamFails checks in a row while TUN up - stopped ai-vps-tun"
            $upstreamFails = 0
        }
    } else { $upstreamFails = 0 }

    # 3) IPv6: только сигнал в лог (сетевые настройки сторож не трогает).
    if (($loop % 10) -eq 0) {
        $v6 = Test-GlobalIpv6
        if ($v6 -and -not $ipv6Warned) { $ipv6Warned = $true; Write-Log 'WARNING: global IPv6 appeared - TUN captures IPv4 only, PAC-ignoring apps may bypass the tunnel' }
        elseif (-not $v6 -and $ipv6Warned) { $ipv6Warned = $false; Write-Log 'global IPv6 gone' }
    }

    # Перезапускать TUN сторож не имеет права - только кнопка VPN-ON вручную.
    Start-Sleep -Seconds $IntervalSec
}
