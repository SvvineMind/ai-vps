<#
    vpn-off.ps1 - кнопка VPN-OFF: выключить TUN-сессию (обычный конец сессии).

    Останавливает ТОЛЬКО задачу 'ai-vps-tun'; PAC-сервер и сторож продолжают
    работать. Сторож тут же закрывает корпоративные домены в hosts (fail-closed),
    остальной интернет не трогается. Если сессия не была поднята - просто
    показывает состояние. Полное выключение схемы - кнопка VPN-FIX.

    Обычно права администратора не нужны; если остановить без них не вышло -
    скрипт сам запросит UAC. Ключ -Quiet: без вывода в консоль (так вызывает меню
    трея). Код выхода: 0 - выключено, 1 - не получилось, 2 - открыто окно от
    администратора (результат в нём).
#>
param([switch]$Quiet)
. (Join-Path $PSScriptRoot 'vpn-common.ps1')
$ErrorActionPreference = 'Continue'

function Off-Say { param([string]$Text) if (-not $Quiet) { Write-Host $Text } }
function Off-Verdict { param([string]$Kind, [string]$Headline, [string[]]$Notes) if (-not $Quiet) { Write-VpnVerdict $Kind $Headline $Notes } }

if (-not $Quiet) { Write-Host '== VPN-OFF: выключение TUN-сессии ==' -ForegroundColor Cyan }

if (-not (Test-VpnTunUp)) {
    $g = Get-VpnHostsGuard
    if ($g.Count -eq $g.Expected) {
        Off-Verdict ok 'РЕЗУЛЬТАТ: УСПЕШНО - VPN уже был выключен' @('Корпоративные домены закрыты в hosts (' + $g.Count + ' строк). Включить VPN: кнопка VPN-ON.')
        exit 0
    }
    Off-Verdict bad 'РЕЗУЛЬТАТ: ВНИМАНИЕ - TUN выключен, а рабочие домены НЕ закрыты в hosts' @('Нажми VPN-FIX - он приведёт hosts в порядок.')
    exit 1
}

Off-Say 'Останавливаю задачу ai-vps-tun...'
$r = Stop-VpnSession
if ($r -ne 'down') {
    if (-not (Test-VpnIsAdmin)) {
        if (-not (Start-VpnElevated -ScriptPath $PSCommandPath -NoExit)) { Show-VpnAlert 'UAC отклонён. Нажми кнопку ещё раз и подтверди запрос.' }
        exit 2
    }
    # Уже администратор, а адаптер не ушёл: добиваем процесс sing-box.
    Off-Say 'Адаптер не ушёл - останавливаю процесс sing-box...'
    try { Get-Process -Name 'sing-box', 'sing-box-1' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction Stop } catch { }
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline -and (Test-VpnTunUp)) { Start-Sleep -Milliseconds 1000 }
}

# Сторож закрывает домены в hosts в течение ~3 с после падения TUN - дожидаемся и проверяем.
Off-Say 'Жду, пока сторож закроет рабочие домены в hosts...'
$deadline = (Get-Date).AddSeconds(12)
$g = Get-VpnHostsGuard
while ((Get-Date) -lt $deadline -and $g.Count -ne $g.Expected) { Start-Sleep -Milliseconds 1000; $g = Get-VpnHostsGuard }

if (Test-VpnTunUp) {
    Off-Verdict bad 'РЕЗУЛЬТАТ: НЕ УСПЕШНО - адаптер singbox_tun всё ещё поднят' @('Нажми VPN-FIX - он принудительно выключает всю схему.')
    exit 1
}
if ($g.Count -eq $g.Expected) {
    Off-Verdict ok 'РЕЗУЛЬТАТ: УСПЕШНО - VPN ВЫКЛЮЧЕН' @(
        'Корпоративные домены закрыты в hosts (' + $g.Count + ' строк): без VPN они не откроются.',
        'Остальной интернет не тронут. Включить снова: кнопка VPN-ON. Это окно можно закрыть.')
    exit 0
}
Off-Verdict bad 'РЕЗУЛЬТАТ: НЕ УСПЕШНО - TUN выключен, но рабочие домены НЕ закрыты в hosts' @('Сторож должен был закрыть их за 3 с. Нажми VPN-FIX.')
exit 1
