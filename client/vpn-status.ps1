<#
    vpn-status.ps1 - диагностика одним взглядом (кнопка VPN-STATUS.cmd на рабочем столе).
    Без прав администратора и без UAC. Проверяет:
      - есть ли интернет вообще (IP-литерал и по доменному имени);
      - доступен ли агент ZCode (его API, как его видит ассистент);
      - что сейчас захватывает трафик (TUN, socks, задачи, hosts).
    Отчёт сохраняется в %TEMP%\tunsb\status-report.txt - когда ассистент снова
    оживёт, он прочитает файл сам, можно просто сказать ему "статус".
#>
$ErrorActionPreference = 'SilentlyContinue'
$Report = Join-Path $env:TEMP 'tunsb\status-report.txt'
if (-not (Test-Path (Split-Path $Report))) { New-Item -ItemType Directory -Path (Split-Path $Report) -Force | Out-Null }
$Log = New-Object System.Collections.Generic.List[string]
function Say { param([string]$t) Write-Host $t; $Log.Add($t) }
function SayOk { param([string]$t) Write-Host $t -ForegroundColor Green; $Log.Add($t) }
function SayBad { param([string]$t) Write-Host $t -ForegroundColor Red; $Log.Add($t) }

function Test-Tcp {
    param([string]$hn, [int]$port, [int]$ms = 2500)
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $ar = $c.BeginConnect($hn, $port, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne($ms)
        $res = $ok -and $c.Connected
        $c.Close()
        return $res
    } catch { return $false }
}
function Curl-Code {
    param([string]$url, [int]$secs = 8)
    $code = & curl.exe --noproxy '*' -s -o NUL -w '%{http_code}' --max-time $secs $url 2>$null
    return ($code -as [int])
}

Say ("== VPN-STATUS  " + (Get-Date -Format s) + " ==")
Say ''
Say 'ИНТЕРНЕТ:'
$t1 = Test-Tcp '1.1.1.1' 443
if ($t1) { SayOk '  TCP 1.1.1.1:443 (без DNS) ........ OK' } else { SayBad '  TCP 1.1.1.1:443 (без DNS) ........ НЕТ' }
$t2 = Test-Tcp 'ya.ru' 443
if ($t2) { SayOk '  ya.ru:443 (DNS + маршрут) ........ OK' } else { SayBad '  ya.ru:443 (DNS + маршрут) ........ НЕТ' }

Say ''
Say 'АГЕНТ (ZCode API):'
$aHttp = Curl-Code 'https://zcode.z.ai'
$aTcp = Test-Tcp '43.109.101.12' 443
if ($aHttp -ge 100) { SayOk ('  HTTPS zcode.z.ai ................. OK (HTTP ' + $aHttp + ')') } else { SayBad ('  HTTPS zcode.z.ai ................. НЕТ (' + $aHttp + ')') }
if ($aTcp) { SayOk '  TCP 43.109.101.12:443 (без DNS) .. OK' } else { SayBad '  TCP 43.109.101.12:443 (без DNS) .. НЕТ' }

Say ''
Say 'СОСТОЯНИЕ СХЕМЫ:'
$sb = @(Get-Process -Name 'sing-box', 'sing-box-1')
if ($sb) { Say ('  sing-box: запущен (pid ' + (($sb | ForEach-Object Id) -join ', ') + ')') } else { Say '  sing-box: не запущен' }
$tun = Get-NetAdapter -IncludeHidden | Where-Object { $_.Name -eq 'singbox_tun' }
$up = [bool]($tun -and $tun.Status -eq 'Up')
if ($up) { Say '  TUN singbox_tun: ПОДНЯТ' } else { Say '  TUN singbox_tun: нет' }
if (Get-NetTCPConnection -LocalPort 10808 -State Listen) { Say '  socks 10808 (v2rayN): слушает' } else { Say '  socks 10808 (v2rayN): НЕ ОТВЕЧАЕТ' }
if (Get-NetTCPConnection -LocalPort 8085 -State Listen) { Say '  PAC-сервер 8085: слушает' } else { SayBad '  PAC-сервер 8085: НЕ ОТВЕЧАЕТ (браузер не получит PAC)' }
$ie = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
if ($ie.AutoConfigURL) { Say ('  системный прокси: PAC (' + $ie.AutoConfigURL + ')') } elseif ($ie.ProxyEnable -eq 1) { Say ('  системный прокси: вкл (' + $ie.ProxyServer + ')') } else { Say '  системный прокси: выкл' }
Get-ScheduledTask | Where-Object { $_.TaskName -like 'ai-vps-*' } | ForEach-Object { Say ('  задача ' + $_.TaskName + ': ' + $_.State) }
# Ожидаемое число строк guard = 1 маркер + домены из единого источника (не хардкод!)
$DomainFile = 'C:\Users\mestr\Documents\AI\AI VPS\client\corporate-domains.txt'
$expect = 17
if (Test-Path $DomainFile) {
    $d = @(Get-Content $DomainFile | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' } | ForEach-Object { $_.Trim() })
    if ($d.Count -gt 0) { $expect = 1 + $d.Count }
}
$hg = @(Get-Content "$env:SystemRoot\System32\drivers\etc\hosts" | Where-Object { $_ -like '*ai-vps corporate guard*' }).Count
Say ('  hosts guard: ' + $hg + ' из ' + $expect + ' строк' + $(if ($hg -eq $expect) { ' (домены закрыты без VPN - норма)' } elseif ($hg -eq 0) { ' (домены НЕ заблокированы!)' } else { ' (НЕПОЛНАЯ блокировка!)' }))

Say ''
Say 'ВЕРДИКТ:'
$internetOk = $t1 -and $t2
if ($internetOk) { SayOk '  интернет есть' } elseif ($t1) { SayBad '  интернет есть, но DNS не работает' } else { SayBad '  интернета нет' }
if ($aHttp -ge 100) { SayOk '  агент (ZCode API) доступен' } elseif ($aTcp) { SayBad '  сеть до агента есть, но HTTPS не отвечает' } else { SayBad '  агент (ZCode API) недоступен' }

if (-not $internetOk -and $up) {
    SayBad '  ПОДСКАЗКА: TUN поднят без живого v2rayN и глушит интернет -> жми VPN-FIX.cmd (или запусти v2rayN)'
} elseif (-not $internetOk) {
    SayBad '  ПОДСКАЗКА: интернета нет даже без схемы - роутер/провайдер, VPN-схема ни при чём'
} elseif ($up -and -not ($aHttp -ge 100)) {
    SayBad '  ПОДСКАЗКА: TUN поднят и режет агента -> в PowerShell: Stop-ScheduledTask ai-vps-tun'
} elseif ($internetOk -and ($aHttp -ge 100)) {
    Say '  ПОДСКАЗКА: всё в порядке; если ассистент молчит - проблема на стороне ZCode-сервиса, а не у тебя'
}

Say ''
Say ('полный отчёт: ' + $Report)
$Log | Set-Content -Path $Report -Encoding utf8
