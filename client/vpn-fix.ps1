<#
    VPN-fix.ps1 - АВАРИЙНОЕ ВЫКЛЮЧЕНИЕ схемы "ai-vps".

    Что делает (и только это):
      1. Останавливает и ОТКЛЮЧАЕТ задачи планировщика ai-vps-tun,
         ai-vps-watchdog и ai-vps-pac - после этого ничего не запустится
         само, ни при входе в систему, ни после падения.
      2. Убивает sing-box (в том числе переименованный) и его циклы перезапуска.
      3. Стирает осиротевшие маршруты TUN-адаптера, если они остались.
      4. Приводит hosts к правилу:
         TUN не работает -> корпоративные домены заблокированы (0.0.0.0),
         TUN работает    -> разблокированы.

    Что НЕ трогает: Windows Firewall, v2rayN, xray, сетевые настройки Windows.

    Запуск: кнопка VPN-FIX на рабочем столе (в окне UAC нажать "Да").
    Ключ -UnblockHosts: снять блокировку доменов в hosts принудительно.
    Итог - строка "РЕЗУЛЬТАТ:" в конце: зелёная "УСПЕШНО - СХЕМА ВЫКЛЮЧЕНА" или красная
    "НЕ УСПЕШНО" с перечнем того, что не вышло.
    От vpn-common.ps1 не зависит намеренно (как сторож и tun-start): аварийное
    выключение обязано работать, даже если кнопки сломаны.
    Подробный лог: %TEMP%\tunsb\vpn-fix.log
#>
param([switch]$UnblockHosts)
$ErrorActionPreference = 'Continue'

$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $IsAdmin) {
    # Ключ -UnblockHosts передаётся в повышенное окно (раньше терялся).
    $extra = ''
    if ($UnblockHosts) { $extra = ' -UnblockHosts' }
    try {
        Start-Process powershell.exe -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -NoExit -File "{0}"{1}' -f $PSCommandPath, $extra) -ErrorAction Stop
    } catch {
        # UAC отклонён: консоль этой (не админской) копии свёрнута - говорим окном.
        try {
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.MessageBox]::Show('UAC отклонён. Нажми кнопку ещё раз и подтверди запрос.', 'VPN-FIX') | Out-Null
        } catch { }
    }
    exit
}

# Лог - рядом с остальными логами схемы (раньше писался "рядом со скриптом", но скрипт
# теперь живёт в репозитории, а логи в репозитории не нужны).
$Log = Join-Path (Join-Path $env:TEMP 'tunsb') 'vpn-fix.log'
try { Start-Transcript -Path $Log -Force | Out-Null } catch { }

Write-Host '== VPN-FIX: аварийное выключение схемы ai-vps ==' -ForegroundColor Cyan
# Что не получилось - собираем сюда: это решает цвет итоговой строки (Write-FixVerdict).
$Fail = @()
$UnblockDone = $false

function Write-FixVerdict {
    # Итог одной строкой "РЕЗУЛЬТАТ:" - как у остальных кнопок. Раньше красная строка
    # про hosts печаталась над зелёным «ГОТОВО» и терялась.
    if ($Fail.Count -gt 0) {
        Write-Host '== РЕЗУЛЬТАТ: НЕ УСПЕШНО - СХЕМА ВЫКЛЮЧЕНА НЕ ДО КОНЦА ==' -ForegroundColor Red
        foreach ($f in $Fail) { Write-Host ('   ' + $f) -ForegroundColor Red }
        Write-Host '   Запусти VPN-FIX ещё раз.' -ForegroundColor Red
    } elseif ($UnblockDone) {
        Write-Host '== РЕЗУЛЬТАТ: УСПЕШНО - СХЕМА ВЫКЛЮЧЕНА, БЛОКИРОВКА В HOSTS СНЯТА ==' -ForegroundColor Yellow
        Write-Host '   ВНИМАНИЕ: рабочие домены теперь открыты напрямую - без VPN они пойдут с реального IP.' -ForegroundColor Yellow
        Write-Host '   Вернуть блокировку: кнопка VPN-FIX ещё раз.' -ForegroundColor Yellow
    } else {
        Write-Host '== РЕЗУЛЬТАТ: УСПЕШНО - СХЕМА ВЫКЛЮЧЕНА ==' -ForegroundColor Green
        Write-Host '   Схема ai-vps выключена и сама не запустится.'
    }
    Write-Host '   Брандмауэр, v2rayN и hosts (кроме п.4) не тронуты.'
    Write-Host '   Включить обратно: кнопка VPN-ON (поднимает все три задачи).'
    Write-Host '   Это окно можно закрыть.'
}

# --- 1. Задачи планировщика ---
foreach ($name in 'ai-vps-tun', 'ai-vps-watchdog', 'ai-vps-pac') {
    $t = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if ($t) {
        Disable-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue | Out-Null
        Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        $st = (Get-ScheduledTask -TaskName $name).State
        Write-Host ("[1] задача '{0}': остановлена и отключена (сейчас: {1})" -f $name, $st)
        if ($st -ne 'Disabled') { $Fail += ("задача {0} не отключилась (сейчас: {1})" -f $name, $st) }
    } else {
        Write-Host ("[1] задача '{0}': не найдена" -f $name)
    }
}

# --- 2. Циклы перезапуска и sing-box ---
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match 'tun-service\.ps1|watchdog-hosts\.ps1' } |
    ForEach-Object {
        Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
        Write-Host ("[2] убит цикл перезапуска: powershell pid {0}" -f $_.ProcessId)
    }
cmd /c "taskkill /F /IM sing-box*.exe" 2>$null | Out-Null
$sb = Get-Process -Name 'sing-box', 'sing-box-1' -ErrorAction SilentlyContinue
if ($sb) {
    $sb | Stop-Process -Force -ErrorAction SilentlyContinue
    Write-Host ("[2] убит sing-box: pid {0}" -f (($sb | ForEach-Object Id) -join ', '))
} else {
    Write-Host '[2] sing-box не был запущен'
}
Start-Sleep -Seconds 2
if (Get-Process -Name 'sing-box', 'sing-box-1' -ErrorAction SilentlyContinue) {
    Write-Host '[2] ВНИМАНИЕ: sing-box всё ещё запущен' -ForegroundColor Red
    $Fail += 'sing-box всё ещё запущен - TUN-сессия могла остаться живой'
}

# --- 3. Осиротевший адаптер и маршруты ---
$ad = Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'singbox_tun' }
if ($ad) {
    Get-NetRoute -InterfaceIndex $ad.ifIndex -ErrorAction SilentlyContinue |
        Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host '[3] адаптер singbox_tun ещё числится - маршруты с него стёрты'
} else {
    Write-Host '[3] TUN-адаптера нет, маршруты чисты'
}

# --- 4. hosts: правило "нет TUN -> корпоративные домены заблокированы" ---
$HostsPath = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$Marker = '# ai-vps corporate guard'
# Список доменов - из того же файла, что и у сторожа (один источник).
$DomainFile = 'C:\Users\mestr\Documents\AI\AI VPS\client\corporate-domains.txt'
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
$tunUp = [bool]($ad -and $ad.Status -eq 'Up')

function Update-HostsBlock {
    param([bool]$Block)
    for ($i = 1; $i -le 5; $i++) {
        try {
            $kept = @(Get-Content $HostsPath -ErrorAction Stop | Where-Object { $_ -notlike "*$Marker*" })
            if ($Block) {
                $kept += $Marker
                foreach ($d in $Domains) { $kept += ("0.0.0.0 " + $d + " " + $Marker) }
            }
            Set-Content -Path $HostsPath -Value $kept -Encoding ascii -ErrorAction Stop
            $check = @(Get-Content $HostsPath -ErrorAction Stop | Where-Object { $_ -like "*$Marker*" }).Count
            if ($Block) { if ($check -eq (1 + $Domains.Count)) { return $true } }
            else { if ($check -eq 0) { return $true } }
        } catch { Start-Sleep -Seconds 1 }
    }
    return $false
}

if ($UnblockHosts) {
    if (Update-HostsBlock -Block $false) {
        Write-Host '[4] hosts: блокировка снята (ключ -UnblockHosts)'
        $UnblockDone = $true
    } else {
        # Раньше этот провал не печатался вовсе: скрипт молча доходил до «ГОТОВО».
        Write-Host '[4] ВНИМАНИЕ: блокировку в hosts снять не удалось (файл был занят) - запусти VPN-FIX ещё раз.' -ForegroundColor Red
        $Fail += 'блокировку в hosts снять не удалось (файл был занят)'
    }
} elseif (-not $tunUp) {
    if (Update-HostsBlock -Block $true) {
        $n = @(Get-Content $HostsPath -ErrorAction SilentlyContinue | Where-Object { $_ -like "*$Marker*" }).Count
        Write-Host ("[4] hosts: корпоративные домены ЗАБЛОКИРОВАНЫ (проверено: {0} строк на месте)" -f $n) -ForegroundColor Yellow
    }
} elseif ($tunUp) {
    if (Update-HostsBlock -Block $false) { Write-Host '[4] hosts: домены разблокированы (TUN работает)' }
}
if (-not $UnblockHosts -and -not $tunUp) {
    $cnt = @(Get-Content $HostsPath -ErrorAction SilentlyContinue | Where-Object { $_ -like "*$Marker*" }).Count
    if ($cnt -ne (1 + $Domains.Count)) {
        Write-Host ('[4] ВНИМАНИЕ: hosts недописан ({0} из {1} строк). Файл был занят - запусти VPN-FIX ещё раз.' -f $cnt, (1 + $Domains.Count)) -ForegroundColor Red
        $Fail += ('hosts недописан ({0} из {1} строк) - файл был занят' -f $cnt, (1 + $Domains.Count))
    }
}

Write-Host ''
Write-FixVerdict

try { Stop-Transcript | Out-Null } catch { }
