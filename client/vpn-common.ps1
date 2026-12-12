<#
    vpn-common.ps1 - общие функции кнопок, статуса и трея (подключается через dot-source).

    Сам ничего не включает и не выключает: читает состояние схемы и делает только
    нейтральные проверки - loopback (socks 10808, PAC 8085) и выходной IP канала
    через socks (ipinfo.io, запас - api.ipify.org). Корпоративные сервисы напрямую
    не опрашиваются никогда.

    Подсказки «что делать» пишутся в одном месте - Get-VpnAdvice: их берут VPN-STATUS,
    вердикты VPN-ON и всплывашка трея.

    Сторож (watchdog-hosts.ps1), tun-start.ps1 и VPN-FIX намеренно НЕ зависят от
    этого файла: kill switch и аварийное выключение обязаны работать, даже если
    кнопки сломаны.
#>
$script:VpnClientDir = $PSScriptRoot
$script:VpnWorkDir   = Join-Path $env:TEMP 'tunsb'
$script:VpnHostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$script:VpnMarker    = '# ai-vps corporate guard'
$script:VpnTasks     = 'ai-vps-tun', 'ai-vps-pac', 'ai-vps-watchdog'
$script:VpnCurl      = Join-Path $env:SystemRoot 'System32\curl.exe'
$script:VpnV2rayNDir = 'C:\Users\mestr\Downloads\v2rayN-windows-64\v2rayN-windows-64'
# Ожидаемый IP выхода (наш VPS). Другая цифра в ответе = канал ведёт не туда.
$script:VpnExitIp    = '109.120.135.29'
$script:VpnReport    = $null   # List[string]: если задан, всё выведенное копируется сюда (отчёт VPN-STATUS)

# ---------- элементарные проверки ----------

function Test-VpnTcp {
    param([string]$TargetHost, [int]$Port, [int]$TimeoutMs = 700)
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $ar = $c.BeginConnect($TargetHost, $Port, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne($TimeoutMs)
        $res = $ok -and $c.Connected
        $c.Close()
        return [bool]$res
    } catch { return $false }
}

function Get-VpnInterfaces {
    # Адаптеры через .NET, а не Get-NetAdapter: без загрузки модуля CIM. Трей спрашивает
    # каждые 3 с - так в разы быстрее и легче. Сторож этим файлом не пользуется.
    [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()
}
function Test-VpnTunUp {
    [bool](Get-VpnInterfaces | Where-Object { $_.Name -eq 'singbox_tun' -and $_.OperationalStatus -eq 'Up' })
}
function Test-VpnSocks { Test-VpnTcp '127.0.0.1' 10808 }
function Test-VpnPac   { Test-VpnTcp '127.0.0.1' 8085 }

function Test-VpnIsAdmin {
    [bool]([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-VpnTaskState {
    param([string]$Name)
    $t = Get-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue
    if ($t) { return [string]$t.State }
    return 'Missing'
}

function Get-VpnDomains {
    # Список доменов - из corporate-domains.txt (единый источник для сторожа и VPN-FIX).
    $file = Join-Path $script:VpnClientDir 'corporate-domains.txt'
    @(Get-Content $file -ErrorAction SilentlyContinue |
        Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' } | ForEach-Object { $_.Trim() })
}

function Get-VpnHostsGuard {
    # Число строк guard в hosts и ожидаемое (1 маркер + домены; не хардкод).
    $domains = @(Get-VpnDomains)
    $markerEsc = [regex]::Escape($script:VpnMarker)
    $count = @(Get-Content $script:VpnHostsPath -ErrorAction SilentlyContinue | Where-Object { $_ -match $markerEsc }).Count
    [pscustomobject]@{ Count = $count; Expected = (1 + $domains.Count) }
}

function Test-VpnGlobalIpv6 {
    # $true, только если машине доступен глобальный IPv6: маршрут ::/0 или адрес 2000::/3.
    # Не в счёт: ULA fd00::/8 (бывают на роутерах без IPv6), link-local и Teredo
    # 2001:0::/32 (адрес есть всегда, интернета через него без ::/0 нет).
    $r = @(Get-NetRoute -AddressFamily IPv6 -ErrorAction SilentlyContinue |
        Where-Object { $_.DestinationPrefix -eq '::/0' })
    if ($r.Count -gt 0) { return $true }
    $a = @(Get-NetIPAddress -AddressFamily IPv6 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -match '^[23][0-9a-f]{3}:' -and $_.IPAddress -notmatch '^2001:0+:' -and $_.PrefixOrigin -ne 'WellKnown' })
    return ($a.Count -gt 0)
}

function Test-VpnOfficeVpn {
    # Рабочий OpenVPN поднят (TAP-/Wintun-адаптер в состоянии Up).
    [bool](Get-VpnInterfaces | Where-Object {
        $_.OperationalStatus -eq 'Up' -and $_.Description -match 'TAP-Windows|Wintun' })
}

function Get-VpnExitIp {
    # Выходной IP канала: нейтральный ipinfo через socks 127.0.0.1:10808.
    # $null = канал не работает (socks мёртв или VPS не отвечает). До ~16 с.
    param([int]$TimeoutSec = 8)
    if (-not (Test-VpnSocks)) { return $null }
    foreach ($url in 'https://ipinfo.io/ip', 'https://api.ipify.org') {
        try { $r = (& $script:VpnCurl -s -m $TimeoutSec --socks5-hostname 127.0.0.1:10808 $url 2>$null) -join '' } catch { $r = '' }
        $r = ("$r").Trim()
        if ($r -match '^[0-9a-fA-F:.]+$' -and $r -match '\d' -and $r.Length -ge 7) { return $r }
    }
    return $null
}

# ---------- сводка состояния и здоровья ----------

function Get-VpnState {
    # WithChannel = дополнительно проверить канал до VPS (сетевая проверка, до ~16 с).
    # SkipSlow   = не трогать задачи/IPv6/рабочий VPN (трей делает это реже и кэширует).
    param([switch]$WithChannel, [switch]$SkipSlow)
    $guard = Get-VpnHostsGuard
    $tun = Test-VpnTunUp
    $s = [pscustomobject]@{
        TunUp = $tun; TunSince = $null
        Socks = (Test-VpnSocks); Pac = (Test-VpnPac)
        TunTask = $null; PacTask = $null; Watchdog = $null
        HostsGuard = $guard.Count; HostsExpected = $guard.Expected
        Ipv6 = $false; OfficeVpn = $false
        ExitIp = $null; ExitChecked = $false
    }
    if ($tun) {
        $p = Get-Process -Name 'sing-box', 'sing-box-1' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($p) { try { $s.TunSince = $p.StartTime } catch { } }
    }
    if (-not $SkipSlow) {
        $s.TunTask = Get-VpnTaskState 'ai-vps-tun'
        $s.PacTask = Get-VpnTaskState 'ai-vps-pac'
        $s.Watchdog = Get-VpnTaskState 'ai-vps-watchdog'
        $s.Ipv6 = Test-VpnGlobalIpv6
        $s.OfficeVpn = Test-VpnOfficeVpn
    }
    if ($WithChannel) { $s.ExitIp = Get-VpnExitIp; $s.ExitChecked = $true }
    $s
}

function Get-VpnHealth {
    # Level: OK | WARN | ALARM; Alarm/Warn - списки пояснений для человека;
    # Codes - те же причины машинными кодами (по ним Get-VpnAdvice даёт «что делать»).
    # ExitIpChecked = канал проверяли (иначе замечаний про канал нет).
    param($State, [string]$ExitIp, [switch]$ExitIpChecked)
    $alarm = @(); $warn = @(); $codes = @()
    $blocked = ($State.HostsGuard -eq $State.HostsExpected)
    $schemeOff = ($State.Watchdog -eq 'Disabled' -and $State.TunTask -eq 'Disabled')
    if ($State.Ipv6) {
        $alarm += 'появился глобальный IPv6: TUN захватывает только IPv4, Codex может уйти мимо туннеля'
        $codes += 'ipv6'
    }
    if ($State.TunUp) {
        if ($State.Watchdog -ne 'Running') {
            $alarm += 'сторож не работает при поднятом TUN - kill switch без надзора'
            $codes += 'tun-watchdog'
        }
        if (-not $State.Socks) {
            $warn += 'v2rayN не отвечает - сторож погасит сессию через ~30 с'
            $codes += 'tun-socks'
        }
        if ($State.HostsGuard -gt 0) {
            $warn += 'hosts ещё блокирует домены при поднятом TUN (сторож снимет блок в течение 3 с)'
            $codes += 'tun-hosts'
        }
        if ($State.PacTask -ne 'Running') {
            $warn += 'PAC-сервер не работает - браузер без маршрутизации'
            $codes += 'tun-pac'
        }
        if ($ExitIpChecked) {
            if (-not $ExitIp) {
                $alarm += 'канал до VPS не работает - переключи профиль в v2rayN'
                $codes += 'channel-dead'
            } elseif ($ExitIp -ne $script:VpnExitIp) {
                $warn += 'канал ведёт через другой IP: ' + $ExitIp
                $codes += 'channel-other'
            }
        }
    } else {
        if (-not $blocked) {
            $alarm += 'корпоративные домены НЕ закрыты в hosts'
            $codes += 'hosts-open'
        } elseif ($State.Watchdog -ne 'Running' -and -not $schemeOff) {
            $warn += 'сторож не работает - домены закрыты, но без надзора'
            $codes += 'watchdog'
        }
    }
    $level = 'OK'
    if ($warn.Count -gt 0) { $level = 'WARN' }
    if ($alarm.Count -gt 0) { $level = 'ALARM' }
    [pscustomobject]@{ Level = $level; Alarm = $alarm; Warn = $warn; SchemeOff = $schemeOff; Codes = $codes }
}

function Get-VpnAdvice {
    # «Что делать» - единственное место, где пишутся подсказки пользователю: их берут
    # VPN-STATUS, вердикты VPN-ON и всплывашка трея. Строки самодостаточные - «ситуация ->
    # действие», поэтому их можно показать отдельно от состояния.
    # Вызывать только как @(Get-VpnAdvice ...): однострочный результат иначе станет скаляром.
    # Запятую перед массивом в return НЕ ставить: с @(...) у вызывающего она даёт вложенный
    # массив, и строки склеиваются в одну.
    # InternetOk / AgentOk - результаты проверок интернета и агента из VPN-STATUS;
    # не переданы - считаются в порядке (трей внешних проверок не делает).
    # Порядок строк = порядок действий: сначала самое срочное.
    param($State, $Health, [bool]$InternetOk = $true, [bool]$AgentOk = $true)
    $codes = @($Health.Codes)
    if (-not $InternetOk) {
        # Без интернета остальные подсказки только путают: одна причина - одно действие.
        if ($State.TunUp) { return @('TUN поднят без живого v2rayN и глушит интернет -> нажми VPN-FIX (или запусти v2rayN).') }
        if ($codes -contains 'hosts-open') {
            return @('Интернета нет даже без схемы -> роутер или провайдер, VPN-схема ни при чём.',
                'Корпоративные домены не закрыты в hosts -> нажми VPN-FIX, он приведёт hosts в порядок.')
        }
        return @('Интернета нет даже без схемы -> роутер или провайдер, VPN-схема ни при чём.')
    }
    $a = @()
    if ($State.TunUp -and -not $AgentOk) { $a += 'TUN поднят и режет агента -> нажми VPN-OFF.' }
    if ($codes -contains 'hosts-open') { $a += 'Корпоративные домены не закрыты в hosts -> нажми VPN-FIX, он приведёт hosts в порядок.' }
    if ($codes -contains 'tun-watchdog' -or $codes -contains 'tun-pac') {
        $parts = @($codes | Where-Object { $_ -eq 'tun-watchdog' -or $_ -eq 'tun-pac' } |
            ForEach-Object { if ($_ -eq 'tun-watchdog') { 'сторож' } else { 'PAC-сервер' } })
        $a += ('При поднятом TUN не работает ' + ($parts -join ' и ') + ' -> нажми VPN-OFF, затем VPN-ON; не помогло - нажми VPN-FIX.')
    }
    if ($codes -contains 'channel-dead') { $a += 'Канал до VPS не работает -> если v2rayN только что запущен, подожди полминуты и нажми VPN-ON ещё раз; не помогло - переключи профиль в v2rayN.' }
    if ($codes -contains 'tun-socks') { $a += 'v2rayN не отвечает -> подожди: сторож погасит сессию через ~30 с. Если интернет встал - нажми VPN-FIX.' }
    if ($codes -contains 'channel-other') { $a += 'Канал ведёт через другой IP -> проверь, какой профиль выбран в v2rayN.' }
    if ($codes -contains 'ipv6') { $a += 'Появился глобальный IPv6 -> выключи IPv6 на роутере или в свойствах адаптера; схема сама его не выключает.' }
    if ($codes -contains 'tun-hosts') { $a += 'Hosts ещё блокирует домены при поднятом TUN -> ничего не нажимай: сторож снимет блок сам (до 3 с).' }
    if ($codes -contains 'watchdog') { $a += 'Сторож не работает - домены закрыты, но без надзора -> нажми VPN-ON (он поднимает все три задачи), затем VPN-OFF, если сессия не нужна.' }
    if ($Health.SchemeOff -and -not $State.TunUp) { $a += 'Схема выключена кнопкой VPN-FIX -> включить обратно: VPN-ON.' }
    if ($a.Count -eq 0) {
        if ($State.TunUp) { $a += 'Всё в норме, ничего делать не нужно. Выключить: кнопка VPN-OFF.' }
        else { $a += 'Всё в норме, ничего делать не нужно. Включить: кнопка VPN-ON.' }
    }
    return $a
}

function Get-VpnDnsText {
    # Каким резолвером пользуется система: при включённом рабочем VPN - офисный.
    $tap = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq 'Up' -and $_.InterfaceDescription -match 'TAP-Windows|Wintun' })
    if ($tap.Count -gt 0) {
        $dns = @((Get-DnsClientServerAddress -InterfaceIndex $tap[0].ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses | Where-Object { $_ })
        return 'рабочий VPN: ' + (($dns | Select-Object -First 2) -join ', ') + ' (офисный резолвер видит имена запросов)'
    }
    $best = $null
    $list = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq 'Up' -and $_.Name -notmatch 'singbox_tun|vEthernet|Radmin|Loopback|Bluetooth|Npcap|WFP' })
    foreach ($a in $list) {
        $dns = @((Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses | Where-Object { $_ })
        if ($dns.Count -eq 0) { continue }
        $m = (Get-NetIPInterface -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).InterfaceMetric
        if (-not $best -or $m -lt $best.Metric) { $best = @{ Metric = $m; Dns = $dns; Name = $a.Name } }
    }
    if ($best) { return 'системный (' + $best.Name + '): ' + (($best.Dns | Select-Object -First 2) -join ', ') }
    return 'не определён'
}

# ---------- вывод ----------

function Write-VpnText {
    param([string]$Text, [ConsoleColor]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
    # Сравнение с $null, а не «if ($list)»: пустой List в PowerShell ложен.
    if ($null -ne $script:VpnReport) { $script:VpnReport.Add($Text) }
}

function Write-VpnLine {
    # Строка состояния "  метка ............... значение". Kind: ok | warn | bad | info
    param([string]$Label, [string]$Value, [string]$Kind = 'info')
    $pad = [math]::Max(2, 28 - $Label.Length)
    $text = '  ' + $Label + (' ' + ('.' * $pad)) + ' ' + $Value
    $color = 'Gray'
    if ($Kind -eq 'ok') { $color = 'Green' } elseif ($Kind -eq 'warn') { $color = 'Yellow' } elseif ($Kind -eq 'bad') { $color = 'Red' }
    Write-VpnText $text $color
}

function Write-VpnVerdict {
    # Итог кнопки одной строкой: Kind = ok | warn | bad.
    param([string]$Kind, [string]$Headline, [string[]]$Notes)
    $color = 'Red'
    if ($Kind -eq 'ok') { $color = 'Green' } elseif ($Kind -eq 'warn') { $color = 'Yellow' }
    Write-Host ''
    Write-VpnText ('== ' + $Headline + ' ==') $color
    foreach ($n in $Notes) { Write-VpnText ('   ' + $n) $color }
}

function Format-VpnElapsed {
    param([datetime]$Since)
    $ts = (Get-Date) - $Since
    if ($ts.TotalSeconds -lt 60) { return 'меньше минуты' }
    if ($ts.TotalHours -ge 1) { return ('{0:#0} ч {1:00} мин' -f [int][math]::Floor($ts.TotalHours), $ts.Minutes) }
    return ('{0:#0} мин' -f [int][math]::Floor($ts.TotalMinutes))
}

function Show-VpnState {
    # Состояние одним экраном: сессия, v2rayN, канал, PAC, сторож, домены, рабочий VPN, IPv6.
    # Печатает только то, что передано: канал - если State.ExitChecked, DNS - по -WithDns.
    param($State, [switch]$WithDns)
    $h = Get-VpnHealth $State $State.ExitIp -ExitIpChecked:([bool]$State.ExitChecked)
    if ($State.TunUp) {
        $v = 'ПОДНЯТА'
        if ($State.TunSince) { $v += ' (' + (Format-VpnElapsed $State.TunSince) + ')' }
        Write-VpnLine 'TUN-сессия' $v 'ok'
    } else { Write-VpnLine 'TUN-сессия' 'выключена' 'info' }
    Write-VpnLine 'v2rayN (socks 10808)' $(if ($State.Socks) { 'жив' } else { 'МЁРТВ' }) $(if ($State.Socks) { 'ok' } else { 'bad' })
    if ($State.ExitChecked) {
        if ($State.ExitIp -eq $script:VpnExitIp) { Write-VpnLine 'Канал до VPS' ('жив, выход ' + $State.ExitIp) 'ok' }
        elseif ($State.ExitIp) { Write-VpnLine 'Канал до VPS' ('РАБОТАЕТ, НО выход ' + $State.ExitIp + ' (ожидался ' + $script:VpnExitIp + ')') 'warn' }
        else { Write-VpnLine 'Канал до VPS' 'НЕ РАБОТАЕТ' 'bad' }
    }
    if ($null -ne $State.PacTask) { Write-VpnLine 'PAC-сервер' $(if ($State.PacTask -eq 'Running') { 'работает' } else { 'НЕ работает (' + $State.PacTask + ')' }) $(if ($State.PacTask -eq 'Running') { 'ok' } else { 'bad' }) }
    if ($null -ne $State.Watchdog) { Write-VpnLine 'Сторож (kill switch)' $(if ($State.Watchdog -eq 'Running') { 'работает' } else { 'НЕ работает (' + $State.Watchdog + ')' }) $(if ($State.Watchdog -eq 'Running') { 'ok' } else { 'bad' }) }
    $blocked = ($State.HostsGuard -eq $State.HostsExpected)
    if ($State.TunUp) { Write-VpnLine 'Рабочие домены' 'через VPN (сессия поднята)' 'ok' }
    elseif ($blocked) { Write-VpnLine 'Рабочие домены' ('закрыты в hosts (' + $State.HostsGuard + ' строк, fail-closed)') 'ok' }
    else { Write-VpnLine 'Рабочие домены' ('НЕ закрыты в hosts: ' + $State.HostsGuard + ' из ' + $State.HostsExpected) 'bad' }
    if ($null -ne $State.OfficeVpn) { Write-VpnLine 'Рабочий VPN' $(if ($State.OfficeVpn) { 'подключён (сосуществует)' } else { 'отключён' }) 'info' }
    if ($null -ne $State.Ipv6) { Write-VpnLine 'IPv6' $(if ($State.Ipv6) { 'ЕСТЬ глобальный - риск' } else { 'нет (норма)' }) $(if ($State.Ipv6) { 'bad' } else { 'ok' }) }
    if ($WithDns) { $t = Get-VpnDnsText; Write-VpnLine 'DNS-резолвер' $t $(if ($State.OfficeVpn) { 'warn' } else { 'info' }) }
}

function Show-VpnHealth {
    # Пояснения к состоянию (что не так), если есть. $true = есть замечания.
    param($Health)
    $any = ($Health.Alarm.Count -gt 0 -or $Health.Warn.Count -gt 0)
    foreach ($a in $Health.Alarm) { Write-VpnText ('  АВАРИЯ: ' + $a) 'Red' }
    foreach ($w in $Health.Warn) { Write-VpnText ('  ВНИМАНИЕ: ' + $w) 'Yellow' }
    $any
}

function Show-VpnAlert {
    # Сообщение поверх всех окон (нужно, когда консоль скрыта - например, UAC отклонён).
    param([string]$Text, [string]$Title = 'ai-vps VPN')
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.MessageBox]::Show($Text, $Title, 'OK', 'Warning') | Out-Null
    } catch { Write-Host $Text -ForegroundColor Yellow }
}

# ---------- действия (только по нажатию кнопки) ----------

function Start-VpnElevated {
    # Перезапускает скрипт от администратора (запрос UAC). $false = UAC отклонён.
    param([string]$ScriptPath, [switch]$NoExit, [string]$ExtraArgs = '')
    $arg = '-NoProfile -ExecutionPolicy Bypass{0} -File "{1}"' -f $(if ($NoExit) { ' -NoExit' } else { '' }), $ScriptPath
    if ($ExtraArgs) { $arg += ' ' + $ExtraArgs }
    try { Start-Process powershell.exe -Verb RunAs -ArgumentList $arg -ErrorAction Stop; return $true }
    catch { return $false }
}

function Start-VpnV2rayN {
    # Запускает v2rayN так же, как при входе в систему (его задача автозапуска, высшие права).
    # Возвращает 'task' | 'exe' | $null (не нашли). Ничего не перезапускает, только запускает.
    $task = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'v2rayNAutoRun*' } | Select-Object -First 1
    if ($task -and $task.State -ne 'Disabled') {
        try { Start-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -ErrorAction Stop; return 'task' } catch { }
    }
    $exe = Join-Path $script:VpnV2rayNDir 'v2rayN.exe'
    if (Test-Path $exe) { Start-Process -FilePath $exe -WorkingDirectory $script:VpnV2rayNDir; return 'exe' }
    return $null
}

function Stop-VpnSession {
    # Обычный конец TUN-сессии: гасит ТОЛЬКО задачу ai-vps-tun (PAC и сторож остаются).
    # Возвращает down | still-up | denied.
    try { Stop-ScheduledTask -TaskName 'ai-vps-tun' -ErrorAction Stop } catch { return 'denied' }
    $deadline = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-VpnTunUp)) { return 'down' }
        Start-Sleep -Milliseconds 1000
    }
    return 'still-up'
}
