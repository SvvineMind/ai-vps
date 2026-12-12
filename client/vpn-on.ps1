<#
    vpn-on.ps1 - кнопка VPN-ON: включить TUN-сессию. Если сессия уже поднята -
    показывает состояние и предлагает её выключить (переключатель).

    Что делает (и только это):
      1. Если v2rayN не запущен - запускает его (как при входе в систему) и ждёт socks
         127.0.0.1:10808. Если socks не ожил - ничего не запускает, интернет не тронет.
      2. Поднимает задачи 'ai-vps-tun', 'ai-vps-pac', 'ai-vps-watchdog' (после VPN-FIX
         все три Disabled - поэтому Enable + Start).
      3. Ждёт адаптер singbox_tun (до 30 с), проверяет канал до VPS нейтральным
         запросом (ipinfo через socks) и выдаёт вердикт - один из исходов:
            УСПЕШНО / УСПЕШНО, ЕСТЬ ЗАМЕЧАНИЯ (жёлтый) /
            TUN ПОДНЯТ, НО КАНАЛ ДО VPS НЕ РАБОТАЕТ или ВЫХОД ЧЕРЕЗ ДРУГОЙ IP /
            НЕ УСПЕШНО - TUN ПОДНЯТ, НО ЕСТЬ АВАРИИ (красный, как значок в трее) / НЕ УСПЕШНО.
         Строки «что делать» - из Get-VpnAdvice (общая функция, как у VPN-STATUS и трея).
      Код выхода: 0 - УСПЕШНО; 2 - TUN поднят, но что-то не так; 1 - НЕ УСПЕШНО.

    Пока TUN поднят, корпоративные домены и Codex ходят через VPN, всё остальное -
    напрямую. Выключить сессию: кнопка VPN-OFF (или значок VPN в трее).
    Полное выключение схемы: кнопка VPN-FIX.
#>
. (Join-Path $PSScriptRoot 'vpn-common.ps1')
$ErrorActionPreference = 'Continue'

function Write-OnResult {
    # Итог включения одним вердиктом; возвращает код выхода. Цвет как у значка трея:
    # замечание - жёлтый, авария - красный (раньше авария была жёлтой и выходила с кодом 0).
    # State должен знать результат канала (ExitIp, ExitChecked).
    param($State, $Health, [string[]]$Advice, [string[]]$Notes)
    $ip = $State.ExitIp
    $problems = @(@($Health.Alarm) | ForEach-Object { 'АВАРИЯ: ' + $_ }) + @(@($Health.Warn) | ForEach-Object { 'ВНИМАНИЕ: ' + $_ })
    if (-not $ip) {
        Write-VpnVerdict warn 'РЕЗУЛЬТАТ: TUN ПОДНЯТ, НО КАНАЛ ДО VPS НЕ РАБОТАЕТ' (@('Codex и рабочие домены сейчас не откроются - закрыто, это не утечка.') + $Advice)
        return 2
    }
    if ($ip -ne $script:VpnExitIp) {
        Write-VpnVerdict warn ('РЕЗУЛЬТАТ: TUN ПОДНЯТ, НО ВЫХОД ЧЕРЕЗ ДРУГОЙ IP (' + $ip + ')') $Advice
        return 2
    }
    if ($Health.Level -eq 'OK') {
        Write-VpnVerdict ok 'РЕЗУЛЬТАТ: УСПЕШНО - VPN ВКЛЮЧЁН' $Notes
        return 0
    }
    if ($Health.Level -eq 'ALARM') {
        Write-VpnVerdict bad 'РЕЗУЛЬТАТ: НЕ УСПЕШНО - TUN ПОДНЯТ, НО ЕСТЬ АВАРИИ' ($Notes + $problems + $Advice)
        return 2
    }
    Write-VpnVerdict warn 'РЕЗУЛЬТАТ: УСПЕШНО - VPN ВКЛЮЧЁН, ЕСТЬ ЗАМЕЧАНИЯ' ($Notes + $problems + $Advice)
    return 0
}

if (-not (Test-VpnIsAdmin)) {
    if (-not (Start-VpnElevated -ScriptPath $PSCommandPath -NoExit)) { Show-VpnAlert 'UAC отклонён. Нажми кнопку ещё раз и подтверди запрос.' }
    exit
}

if (Test-VpnTunUp) {
    Write-Host '== VPN-ON: сессия УЖЕ ПОДНЯТА ==' -ForegroundColor Cyan
    Write-Host 'Проверяю канал до VPS...'
    $st = Get-VpnState -WithChannel
    $h = Get-VpnHealth $st $st.ExitIp -ExitIpChecked
    Write-Host ''
    Show-VpnState $st
    [void](Show-VpnHealth $h)
    if ($h.Level -ne 'OK') {
        foreach ($a in @(Get-VpnAdvice $st $h)) { Write-Host ('  Что делать: ' + $a) -ForegroundColor Yellow }
    }
    Write-Host ''
    $ans = Read-Host 'Выключить сессию? [y/N]'
    if ($ans -match '^[YyДд]$') { & (Join-Path $PSScriptRoot 'vpn-off.ps1'); exit $LASTEXITCODE }
    Write-Host 'Оставляю включённой. Это окно можно закрыть.' -ForegroundColor Yellow
    exit 0
}

Write-Host '== VPN-ON: включение TUN-сессии ==' -ForegroundColor Cyan

# 1) апстрим: v2rayN должен быть жив ДО запуска TUN (иначе TUN не поднимается)
if (Test-VpnSocks) {
    Write-Host 'v2rayN (socks 127.0.0.1:10808): жив'
} else {
    if (Get-Process -Name 'v2rayN' -ErrorAction SilentlyContinue) {
        Write-Host 'v2rayN запущен, но socks ещё не отвечает - жду (до 45 с)...'
    } else {
        Write-Host 'v2rayN не запущен - запускаю (как при входе в систему)...'
        if (-not (Start-VpnV2rayN)) {
            Write-VpnVerdict bad 'РЕЗУЛЬТАТ: НЕ УСПЕШНО - v2rayN не найден' @('Запусти v2rayN вручную и нажми кнопку ещё раз. Интернет не тронут.')
            exit 1
        }
    }
    $deadline = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline -and -not (Test-VpnSocks)) { Start-Sleep -Milliseconds 1500 }
    if (-not (Test-VpnSocks)) {
        Write-VpnVerdict bad 'РЕЗУЛЬТАТ: НЕ УСПЕШНО - socks 127.0.0.1:10808 не ответил за 45 с' @('Открой v2rayN, дождись, пока он подключится, и нажми кнопку ещё раз. Интернет не тронут.')
        exit 1
    }
    Write-Host 'v2rayN (socks 127.0.0.1:10808): жив'
}

# 2) задачи: после VPN-FIX все три Disabled - кнопка поднимает их заново (Enable + Start).
foreach ($t in $script:VpnTasks) {
    $task = Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
    if ($task -and $task.State -eq 'Disabled') { Enable-ScheduledTask -TaskName $t | Out-Null }
    if ($task -and $task.State -ne 'Running') { Start-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue }
}
Write-Host 'Запуск отправлен: жду адаптер singbox_tun (до 30 с)...'

# 3) адаптер
$ad = $false
$deadline = (Get-Date).AddSeconds(30)
while ((Get-Date) -lt $deadline) {
    if (Test-VpnTunUp) { $ad = $true; break }
    Start-Sleep -Seconds 2
}
foreach ($t in $script:VpnTasks) {
    $s = Get-VpnTaskState $t
    Write-VpnLine ('задача ' + $t) $s $(if ($s -eq 'Running') { 'ok' } else { 'bad' })
}
if (-not $ad) {
    Write-VpnVerdict bad 'РЕЗУЛЬТАТ: НЕ УСПЕШНО - адаптер singbox_tun не поднялся за 30 с' @('Смотри лог: %TEMP%\tunsb\tun-start.log или нажми кнопку VPN-STATUS.')
    exit 1
}

# 4) сквозная проверка: жив ли канал до VPS (адаптер поднят ещё не значит, что VPN работает)
Write-Host 'Проверяю канал до VPS (ipinfo через socks)...'
$ip = Get-VpnExitIp
$st = Get-VpnState
$st.ExitIp = $ip
$st.ExitChecked = $true   # результат канала - в снимке: так его видят Show-VpnState, Get-VpnHealth и Get-VpnAdvice
Write-Host ''
Show-VpnState $st
$h = Get-VpnHealth $st $ip -ExitIpChecked
$advice = @(Get-VpnAdvice $st $h)
$notes = @('Выход для VPN-доменов: ' + $ip + '. Рабочие домены и Codex - через VPN, всё остальное - напрямую.',
    'Выключить: кнопка VPN-OFF или значок VPN в трее. Это окно можно закрыть.')
exit (Write-OnResult $st $h $advice $notes)
