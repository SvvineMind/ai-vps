<#
    install-buttons.ps1 - кнопки на рабочем столе, автозапуск значка в трее и личность
    отправителя уведомлений.

    Создаёт на рабочем столе ярлыки VPN-ON / VPN-OFF / VPN-STATUS / VPN-FIX со своими
    значками и ярлык VPN-tray в папке «Автозагрузка». Ярлыки указывают ПРЯМО на скрипты
    в этом каталоге: копий на рабочем столе больше нет (устаревшая копия дважды
    показывала пользователю старый код). Значки - плитки в стиле Windows 11 с глифами
    системного шрифта; генерируются в %USERPROFILE%\.ai-vps\icons (рисует vpn-icons.ps1,
    туда же смотреть цвета и пропорции).

    Родные уведомления Windows приходят от имени «VPN» со своим значком. Для этого
    регистрируется личность приложения - одна запись в реестре текущего пользователя
    (HKCU\Software\Classes\AppUserModelId); записи в меню «Пуск» не нужно.

    Сеть и задачи планировщика не трогает. Запуск: от обычного пользователя; повторный
    запуск пересоздаёт ярлыки и значки (после смены акцента системы - перезапустить,
    чтобы плитки перерисовались новым цветом). Ключ -NoTray - без автозапуска значка в трее.

    Старые кнопки (.cmd и копии .ps1 на рабочем столе) выведены из обихода 2026-12-09.
#>
param([switch]$NoTray)
$ErrorActionPreference = 'Stop'

$dir = $PSScriptRoot
$desktop = [Environment]::GetFolderPath('Desktop')
$startup = [Environment]::GetFolderPath('Startup')
$ps = (Get-Command powershell.exe).Source
# Рисование значков, оттенки акцента и имя отправителя уведомлений - в vpn-icons.ps1.
. (Join-Path $dir 'vpn-icons.ps1')
$iconDir = $script:VpnIconDir

function New-Shortcut {
    param([string]$Path, [string]$Arguments, [string]$Icon, [string]$Description, [int]$Style)
    $ws = New-Object -ComObject WScript.Shell
    $s = $ws.CreateShortcut($Path)
    $s.TargetPath = $ps
    $s.Arguments = $Arguments
    $s.WorkingDirectory = $dir
    $s.IconLocation = $Icon + ',0'
    $s.Description = $Description
    $s.WindowStyle = $Style
    $s.Save()
}

if (-not (Test-Path $iconDir)) { New-Item -ItemType Directory -Path $iconDir -Force | Out-Null }
$accent = Get-VpnAccent

# Style 7 = свернуто: первое (не админское) окно кнопки мигнёт в панели задач и закроется,
# результат покажет окно от администратора. Style 1 = обычное окно.
$buttons = @(
    @{ Name = 'VPN-ON';     Kind = 'on';     Icon = 'vpn-on';     Style = 7; Script = 'vpn-on.ps1';     NoExit = $false
       Desc = 'Включить VPN-сессию: рабочие домены и Codex через VPN (будет запрос UAC)' }
    @{ Name = 'VPN-OFF';    Kind = 'off';    Icon = 'vpn-off';    Style = 1; Script = 'vpn-off.ps1';    NoExit = $true
       Desc = 'Выключить VPN-сессию: рабочие домены закрываются в hosts' }
    @{ Name = 'VPN-STATUS'; Kind = 'status'; Icon = 'vpn-status'; Style = 1; Script = 'vpn-status.ps1'; NoExit = $true
       Desc = 'Состояние схемы одним экраном (без UAC)' }
    @{ Name = 'VPN-FIX';    Kind = 'fix';    Icon = 'vpn-fix';    Style = 7; Script = 'vpn-fix.ps1';    NoExit = $false
       Desc = 'АВАРИЙНО: выключить всю схему - задачи и TUN (будет запрос UAC)' }
)
foreach ($b in $buttons) {
    $ico = Join-Path $iconDir ($b.Icon + '.ico')
    Save-IconFile $b.Kind $ico $accent.Accent
    $arg = '-NoProfile -ExecutionPolicy Bypass{0} -File "{1}"' -f $(if ($b.NoExit) { ' -NoExit' } else { '' }), (Join-Path $dir $b.Script)
    New-Shortcut -Path (Join-Path $desktop ($b.Name + '.lnk')) -Arguments $arg -Icon $ico -Description $b.Desc -Style $b.Style
    Write-Host ('ярлык: ' + $b.Name)
}
# Пятый значок - акцентная плитка «VPN»: ею подписываются уведомления трея (vpn.png, его
# пишёт Register-VpnToastIdentity), она же у ярлыка автозапуска трея.
Save-IconFile 'vpn' (Join-Path $iconDir 'vpn.ico') $accent.Accent
Register-VpnToastIdentity
Write-Host ('отправитель уведомлений: ' + $script:VpnToastName + ' (реестр текущего пользователя, AppUserModelId\' + $script:VpnToastAumid + ')')

# Значки прежнего рисунка (кружки) больше ничьи.
foreach ($old in 'on', 'off', 'status', 'fix') {
    Remove-Item (Join-Path $iconDir ($old + '.ico')) -Force -ErrorAction SilentlyContinue
}
if (-not $NoTray) {
    $arg = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $dir 'vpn-tray.ps1')
    New-Shortcut -Path (Join-Path $startup 'VPN-tray.lnk') -Arguments $arg -Icon (Join-Path $iconDir 'vpn.ico') -Description 'Значок VPN в трее (индикатор состояния схемы)' -Style 7
    Write-Host ('автозапуск трея: ' + (Join-Path $startup 'VPN-tray.lnk'))
}
Write-Host ''
Write-Host 'ГОТОВО. Кнопки на рабочем столе: VPN-ON, VPN-OFF, VPN-STATUS, VPN-FIX.' -ForegroundColor Green
Write-Host ('Значки: ' + $iconDir)
