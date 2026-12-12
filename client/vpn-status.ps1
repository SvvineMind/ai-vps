<#
    vpn-status.ps1 - состояние схемы одним экраном (кнопка VPN-STATUS, без UAC).

    Показывает: TUN-сессию, v2rayN, канал до VPS (нейтральный ipinfo через socks),
    PAC, сторож, рабочие домены, рабочий VPN, IPv6, DNS - плюс проверяет интернет
    вообще и доступность агента ZCode (его API, как его видит ассистент).

    Ничего не включает и не выключает. Отчёт сохраняется в %TEMP%\tunsb\status-report.txt:
    когда ассистент снова оживёт, он прочитает файл сам - можно просто сказать ему «статус».
#>
. (Join-Path $PSScriptRoot 'vpn-common.ps1')
$ErrorActionPreference = 'SilentlyContinue'
$Report = Join-Path $env:TEMP 'tunsb\status-report.txt'
if (-not (Test-Path (Split-Path $Report))) { New-Item -ItemType Directory -Path (Split-Path $Report) -Force | Out-Null }
$script:VpnReport = New-Object System.Collections.Generic.List[string]

function Test-Tcp {
    param([string]$HostName, [int]$Port, [int]$Ms = 2500)
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $ar = $c.BeginConnect($HostName, $Port, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne($Ms)
        $res = $ok -and $c.Connected
        $c.Close()
        return $res
    } catch { return $false }
}
function Curl-Code {
    param([string]$Url, [int]$Secs = 8)
    # --noproxy '*': проверяем сеть напрямую, минуя системный PAC-прокси
    $code = & $script:VpnCurl --noproxy '*' -s -o NUL -w '%{http_code}' --max-time $Secs $Url 2>$null
    return ($code -as [int])
}

# Заголовок и строка ожидания - только на экран (Write-Host, не в отчёт): после всех
# проверок экран очищается, и вердикт остаётся первой строкой.
Write-Host ('== VPN-STATUS  ' + (Get-Date -Format s) + ' ==') -ForegroundColor Cyan
Write-Host 'Собираю состояние: канал до VPS - до 16 с, затем интернет и агент...'

# --- проверки (пока ничего не печатаем) ---
$st = Get-VpnState -WithChannel
$t1 = Test-Tcp '1.1.1.1' 443
$t2 = Test-Tcp 'ya.ru' 443
$aHttp = Curl-Code 'https://zcode.z.ai'
$aTcp = Test-Tcp '43.109.101.12' 443

$h = Get-VpnHealth $st $st.ExitIp -ExitIpChecked
$internetOk = [bool]($t1 -and $t2)
$agentOk = [bool]($aHttp -ge 100)
$advice = @(Get-VpnAdvice $st $h -InternetOk $internetOk -AgentOk $agentOk)
$any = [bool]($h.Alarm.Count -gt 0 -or $h.Warn.Count -gt 0 -or -not $internetOk -or -not $agentOk)
$stamp = Get-Date -Format s

try { Clear-Host } catch { }

# --- 1) вердикт - первая строка ---
if ($any) {
    Write-VpnText '== ЕСТЬ ПРОБЛЕМЫ - смотри строки АВАРИЯ / ВНИМАНИЕ ниже ==' 'Red'
} elseif ($st.TunUp) {
    Write-VpnText '== ВСЁ В ПОРЯДКЕ: VPN РАБОТАЕТ ==' 'Green'
} else {
    Write-VpnText '== ВСЁ В ПОРЯДКЕ: VPN выключен, рабочие домены закрыты ==' 'Green'
}

# --- 2) что делать: все подходящие подсказки, тексты - из Get-VpnAdvice ---
Write-VpnText ''
Write-VpnText 'ЧТО ДЕЛАТЬ:' 'Cyan'
$adviceColor = 'Gray'
if ($any) { $adviceColor = 'Yellow' }
foreach ($a in $advice) { Write-VpnText ('  ' + $a) $adviceColor }

# --- 3) причины (что не так) ---
if ($any) {
    Write-VpnText ''
    [void](Show-VpnHealth $h)
    if (-not $internetOk) {
        if ($t1) { Write-VpnText '  АВАРИЯ: интернет есть, но DNS не работает' 'Red' } else { Write-VpnText '  АВАРИЯ: интернета нет' 'Red' }
    }
    if (-not $agentOk) {
        if ($aTcp) { Write-VpnText '  АВАРИЯ: сеть до агента есть, но HTTPS не отвечает' 'Red' } else { Write-VpnText '  АВАРИЯ: агент (ZCode API) недоступен' 'Red' }
    }
}

# --- 4) состояние схемы ---
Write-VpnText ''
Write-VpnText 'СОСТОЯНИЕ СХЕМЫ:' 'Cyan'
Show-VpnState $st -WithDns
$ie = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
if ($ie.AutoConfigURL) { Write-VpnLine 'Системный прокси' ('PAC: ' + $ie.AutoConfigURL) 'info' }
elseif ($ie.ProxyEnable -eq 1) { Write-VpnLine 'Системный прокси' ('включён вручную (' + $ie.ProxyServer + ')') 'warn' }
else { Write-VpnLine 'Системный прокси' 'ВЫКЛЮН - браузер идёт мимо PAC' 'bad' }
foreach ($t in $script:VpnTasks) {
    $s = Get-VpnTaskState $t
    Write-VpnLine ('Задача ' + $t) $s $(if ($s -eq 'Running') { 'ok' } else { 'bad' })
}
$sb = @(Get-Process -Name 'sing-box', 'sing-box-1')
Write-VpnLine 'sing-box' $(if ($sb.Count -gt 0) { 'запущен (pid ' + (($sb | ForEach-Object Id) -join ', ') + ')' } else { 'не запущен' }) 'info'

# --- 5) интернет ---
Write-VpnText ''
Write-VpnText 'ИНТЕРНЕТ:' 'Cyan'
Write-VpnLine '1.1.1.1:443 (без DNS)' $(if ($t1) { 'OK' } else { 'НЕТ' }) $(if ($t1) { 'ok' } else { 'bad' })
Write-VpnLine 'ya.ru:443 (DNS + маршрут)' $(if ($t2) { 'OK' } else { 'НЕТ' }) $(if ($t2) { 'ok' } else { 'bad' })

# --- 6) агент ---
Write-VpnText ''
Write-VpnText 'АГЕНТ (ZCode API):' 'Cyan'
Write-VpnLine 'HTTPS zcode.z.ai' $(if ($aHttp -ge 100) { 'OK (HTTP ' + $aHttp + ')' } else { 'НЕТ (' + $aHttp + ')' }) $(if ($aHttp -ge 100) { 'ok' } else { 'bad' })
Write-VpnLine 'TCP 43.109.101.12:443' $(if ($aTcp) { 'OK' } else { 'НЕТ' }) $(if ($aTcp) { 'ok' } else { 'bad' })

Write-VpnText ''
Write-VpnText ('полный отчёт: ' + $Report + '  (замер ' + $stamp + ')')
$script:VpnReport | Set-Content -Path $Report -Encoding utf8
