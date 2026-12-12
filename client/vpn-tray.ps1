<#
    vpn-tray.ps1 - значок VPN в области уведомлений (трей). Без прав администратора.

    Только ПОКАЗЫВАЕТ состояние схемы и по клику запускает те же кнопки, что и на
    рабочем столе (VPN-ON / VPN-OFF / VPN-STATUS / VPN-FIX). Сам ничего не включает,
    не выключает и не перезапускает. Сеть не трогает: только loopback (socks 10808,
    PAC 8085), чтение задач планировщика и hosts - ни одного внешнего запроса.

    Значок - глиф «VPN» системным шрифтом значков, состояние показывает цвет: акцент
    системы - сессия поднята, всё в норме; серый - VPN выключен, рабочие домены закрыты;
    жёлтый - есть замечание; красный - авария (сторож не работает, домены не закрыты,
    появился глобальный IPv6). Цвета берутся по теме панели задач и акценту системы,
    при их смене значок перерисовывается (рисует vpn-icons.ps1).
    Подсказка значка - состояние и время сессии. Значок следует за состоянием сразу,
    уведомление - когда новое состояние продержалось три опроса подряд (около 6 с):
    так не звенит «жёлтая» фаза в первые секунды сессии. Уведомление - родное, Windows 11,
    от имени «VPN» (отправителя регистрирует install-buttons.ps1); если его нет - прежняя
    всплывашка. Текст - те же строки «что делать», что у кнопок (Get-VpnAdvice).
    Автозапуск - ярлык VPN-tray в папке «Автозагрузка» (создаёт install-buttons.ps1).
    Место значка - область скрытых значков (за шевроном ^), как просил пользователь;
    на видимую часть панели задач его не закреплять.
    Выход - пункт меню значка или файл %TEMP%\tunsb\tray.stop (создать и дождаться
    выхода - так перезапускает агент: убитый силой процесс оставляет в трее «мёртвый»
    значок). На саму схему выход не влияет.
#>
. (Join-Path $PSScriptRoot 'vpn-common.ps1')
. (Join-Path $PSScriptRoot 'vpn-icons.ps1')
$ErrorActionPreference = 'Continue'

# Второй экземпляр не нужен: молча выходим.
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\ai-vps-vpn-tray', [ref]$created)
if (-not $created) { return }

$script:desktop = [Environment]::GetFolderPath('Desktop')
$script:trayLog = Join-Path $script:VpnWorkDir 'tray.log'

function Write-TrayLog { param([string]$Text) try { "$(Get-Date -Format o) $Text" | Out-File -FilePath $script:trayLog -Append -Encoding utf8 } catch { } }

function Add-TrayNativeType {
    if ('VpnTrayNative' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class VpnTrayNative
{
    [DllImport("user32.dll")] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);

    // Сторона мелкого значка в пикселях в настоящем масштабе экрана. Процесс powershell.exe
    // масштаба не видит (всегда 96 dpi), поэтому значок рисовался в 16 px, и Windows
    // растягивала его до 20 при 125 %. Масштаб включаем только на время замера и только
    // для этого потока: меню и окна трея остаются прежними.
    public static int TrayIconSize()
    {
        IntPtr previous = SetThreadDpiAwarenessContext(new IntPtr(-2));   // -2 = SYSTEM_AWARE
        try { return GetSystemMetrics(49); }                              // 49 = SM_CXSMICON
        finally { SetThreadDpiAwarenessContext(previous); }
    }
}
'@
}

Add-Type -AssemblyName System.Windows.Forms
try { Add-TrayNativeType; $script:iconSize = [math]::Max(16, [VpnTrayNative]::TrayIconSize()) }
catch { $script:iconSize = [math]::Max(16, [System.Windows.Forms.SystemInformation]::SmallIconSize.Width) }

function New-TrayIconSet {
    # Четыре значка под текущую тему панели задач и акцент системы. Возвращает прежний
    # набор: его уничтожает вызывающий, когда значок в трее уже указывает на новый.
    param([bool]$LightTaskbar, $Accent)
    $old = $script:icons
    $script:icons = @{}
    foreach ($kind in 'on', 'off', 'warn', 'alarm') {
        $bmp = New-TrayGlyph $kind $script:iconSize $LightTaskbar $Accent
        # Bitmap и хэндл держим в объекте: пока он жив, GDI их не заберёт.
        $h = $bmp.GetHicon()
        $script:icons[$kind] = [pscustomobject]@{ Icon = [System.Drawing.Icon]::FromHandle($h); Bitmap = $bmp; Handle = $h }
    }
    $old
}

function Remove-TrayIconSet {
    param($Set)
    if ($null -eq $Set) { return }
    foreach ($i in $Set.Values) {
        [void][VpnTrayNative]::DestroyIcon($i.Handle)
        $i.Icon.Dispose(); $i.Bitmap.Dispose()
    }
}

function Get-TrayThemeSig {
    # Меняется, когда пользователь сменил тему панели задач или акцент системы.
    $a = Get-VpnAccent
    '{0}|{1}|{2}' -f (Test-VpnTaskbarLight), $a.Dark1.ToArgb(), $a.Light2.ToArgb()
}

function Update-TrayIcons {
    # Перерисовывает значки и ставит в трей значок текущего состояния.
    $script:themeSig = $script:themeSigNow
    $light = Test-VpnTaskbarLight
    $accent = Get-VpnAccent
    Remove-TrayIconSet (New-TrayIconSet $light $accent)
    if ($script:kind) { $notify.Icon = $script:icons[$script:kind].Icon }
    Write-TrayLog ('icons redrawn: taskbar ' + $(if ($light) { 'light' } else { 'dark' }) + '; accent ' + ('{0:X2}{1:X2}{2:X2}' -f $accent.Accent.R, $accent.Accent.G, $accent.Accent.B))
}

function Update-TrayState {
    # Быстрые проверки - каждый тик; задачи, тема, IPv6, рабочий VPN - редко.
    $script:tick++
    $fast = Get-VpnState -SkipSlow
    $s = $script:state
    # TUN только что поднялся: задачи проверяем сразу, не ждём редкого опроса - иначе в кэше
    # до 15 с держится «задача не работает», и сессия начинается с ложной аварии.
    $turnedUp = ($fast.TunUp -and -not $s.TunUp)
    $s.TunUp = $fast.TunUp; $s.TunSince = $fast.TunSince; $s.Socks = $fast.Socks; $s.Pac = $fast.Pac
    $s.HostsGuard = $fast.HostsGuard; $s.HostsExpected = $fast.HostsExpected
    if (($script:tick % 5) -eq 1 -or $turnedUp) {
        $s.TunTask = Get-VpnTaskState 'ai-vps-tun'
        $s.PacTask = Get-VpnTaskState 'ai-vps-pac'
        $s.Watchdog = Get-VpnTaskState 'ai-vps-watchdog'
        $script:themeSigNow = Get-TrayThemeSig
    }
    if (($script:tick % 20) -eq 3) { $s.Ipv6 = Test-VpnGlobalIpv6; $s.OfficeVpn = Test-VpnOfficeVpn }
}

function Get-TrayTip {
    param($Health)
    $s = $script:state
    $tip = 'VPN выключен, рабочие домены закрыты'
    if ($s.TunUp) {
        $tip = 'VPN: сессия поднята'
        if ($s.TunSince) { $tip += ' (' + (Format-VpnElapsed $s.TunSince) + ')' }
    }
    elseif ($Health.SchemeOff) { $tip = 'VPN: схема выключена (VPN-FIX). Включить - VPN-ON' }
    if ($Health.Alarm.Count -gt 0) { $tip = 'АВАРИЯ: ' + $Health.Alarm[0] }
    elseif ($Health.Warn.Count -gt 0) { $tip = 'ВНИМАНИЕ: ' + $Health.Warn[0] }
    if ($tip.Length -gt 62) { $tip = $tip.Substring(0, 59) + '...' }
    $tip
}

function Get-TrayBalloon {
    # Текст уведомления при смене состояния: «что делать» из Get-VpnAdvice (те же строки,
    # что у кнопок). Для ровных состояний (включено без замечаний / выключено, домены
    # закрыты) - своя короткая строка: «всё в норме» в уведомлении не нужно.
    param($Health, [string]$Kind)
    if ($Kind -eq 'on') { return 'Сессия поднята, всё в норме. Рабочие домены и Codex - через VPN, всё остальное - напрямую. Выключить: VPN-OFF или меню значка.' }
    if ($Kind -eq 'off' -and -not $Health.SchemeOff) { return 'Рабочие домены закрыты в hosts: без VPN они не откроются. Включить: VPN-ON.' }
    # Целиком помещаются только первые строки (запасной всплывашке нужно до 255 знаков); режем
    # по границе строки, а не посреди слова.
    $text = ''
    foreach ($a in @(Get-VpnAdvice $script:state $Health)) {
        if ($text -and ($text.Length + $a.Length + 1) -gt 240) { break }
        if ($text) { $text += ' ' }
        $text += $a
    }
    if ($text.Length -gt 240) { $text = $text.Substring(0, 237) + '...' }
    $text
}

function Get-TrayKind {
    # Цвет значка по здоровью схемы: alarm | warn | on | off.
    param($Health)
    if ($Health.Level -eq 'ALARM') { return 'alarm' }
    if ($Health.Level -eq 'WARN') { return 'warn' }
    if ($script:state.TunUp) { return 'on' }
    'off'
}

function Step-TrayState {
    # Один шаг по вычисленному состоянию $Kind (on | off | warn | alarm).
    # Значок следует за состоянием сразу. Уведомление - только когда состояние продержалось
    # $script:ConfirmPolls опросов подряд: в первые секунды сессии hosts снимает блок позже,
    # чем поднимается TUN, и без выдержки сессия начинается с ложного «замечания».
    # Состояние после запуска трея - ещё не новость: спокойное не объявляем, проблему
    # (замечание, аварию) объявим, когда она подтвердится.
    # Возвращает @{ Icon = цвет, который надо поставить, или $null; Toast = состояние,
    # о котором надо сообщить, или $null }.
    param([string]$Kind)
    $res = @{ Icon = $null; Toast = $null }
    if ($Kind -ne $script:kind) { $script:kind = $Kind; $res.Icon = $Kind }
    if ($Kind -eq $script:cand) { $script:candN++ } else { $script:cand = $Kind; $script:candN = 1 }
    if ($Kind -eq $script:stable) { $script:candAge = 0 } else { $script:candAge++ }
    $holds = ($script:candN -ge $script:ConfirmPolls)
    # Скачет между состояниями дольше двух выдержек, ни разу не продержавшись, - один раз
    # сообщаем то, что есть сейчас; пока не установится, больше не дёргаем.
    $flaps = ($script:candAge -ge 2 * $script:ConfirmPolls -and -not $script:flapTold)
    if ($Kind -ne $script:stable -and ($holds -or $flaps)) {
        $script:stable = $Kind
        if (-not ($script:silent -and ($Kind -eq 'on' -or $Kind -eq 'off'))) { $res.Toast = $Kind }
        $script:silent = $false
    }
    if ($holds) { $script:flapTold = $false } elseif ($flaps) { $script:flapTold = $true }
    $res
}

function Get-TrayToastXml {
    # Разметка родного уведомления: заголовок и один абзац. Строки «что делать» написаны
    # для консоли («->» и « - »); в уведомлении они набираются типографски, как в макете.
    param([string]$Title, [string]$Text)
    $esc = { param($s) [System.Security.SecurityElement]::Escape((($s -replace ' -> ', ' → ') -replace ' - ', ' — ')) }
    '<toast><visual><binding template="ToastGeneric"><text>' + (& $esc $Title) + '</text><text>' + (& $esc $Text) + '</text></binding></visual></toast>'
}

function Show-TrayToast {
    # Родное уведомление Windows (отправитель «VPN» - его регистрирует install-buttons.ps1).
    # Один Tag и Group на все состояния: новое уведомление заменяет прежнее, в центре
    # уведомлений ничего не копится.
    param([string]$Title, [string]$Text)
    try {
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.UI.Notifications.ToastNotification, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml((Get-TrayToastXml $Title $Text))
        $toast = [Windows.UI.Notifications.ToastNotification]::new($xml)
        $toast.Tag = 'state'; $toast.Group = 'vpn'
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($script:VpnToastAumid).Show($toast)
        $true
    } catch { Write-TrayLog ('toast failed: ' + $_.Exception.Message); $false }
}

function Show-TrayNotice {
    # Уведомление о состоянии $Kind. Родное уведомление - если личность отправителя
    # зарегистрирована; иначе Windows молча его отбрасывает, и тогда запасной путь -
    # прежняя всплывашка (вариант А).
    param([string]$Kind, $Health)
    $title = 'VPN выключен'
    $bIcon = 'None'
    if ($Kind -eq 'on') { $title = 'VPN включён'; $bIcon = 'Info' }
    elseif ($Kind -eq 'warn') { $title = 'VPN: есть замечание'; $bIcon = 'Warning' }
    elseif ($Kind -eq 'alarm') { $title = 'VPN: АВАРИЯ'; $bIcon = 'Error' }
    $msg = Get-TrayBalloon $Health $Kind
    $sent = $false
    if (Test-Path $script:VpnToastIdKey) { $sent = Show-TrayToast $title $msg }
    if ($sent) { Write-TrayLog ('toast -> ' + $Kind + '; ' + $title + ': ' + $msg); return }
    if (-not $script:notedNoToast) {
        Write-TrayLog 'native toast unavailable (run install-buttons.ps1 to register the sender); using balloon'
        $script:notedNoToast = $true
    }
    Write-TrayLog ('balloon -> ' + $Kind + '; ' + $title + ': ' + $msg)
    try { $notify.ShowBalloonTip(5000, $title, $msg, [System.Windows.Forms.ToolTipIcon]$bIcon) } catch { }
}

function Start-TrayButton {
    # Запускает кнопку так же, как двойной клик по ней на рабочем столе.
    param([string]$Name)
    $lnk = Join-Path $script:desktop ($Name + '.lnk')
    if (Test-Path $lnk) { Start-Process -FilePath $lnk; return }
    # Ярлыка нет (например, его удалили) - запускаем скрипт напрямую, той же командой.
    $file = $null
    foreach ($pair in @(@('VPN-ON', 'vpn-on.ps1'), @('VPN-STATUS', 'vpn-status.ps1'), @('VPN-FIX', 'vpn-fix.ps1'))) {
        if ($pair[0] -eq $Name) { $file = Join-Path $script:VpnClientDir $pair[1] }
    }
    if ($file) { Start-Process powershell.exe -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $file) }
}

function New-TrayMenu {
    # Меню значка. «Включить» и «Выключить» гаснут по состоянию - их меняет Refresh-Tray.
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $script:miOn = $menu.Items.Add('Включить VPN')
    $script:miOff = $menu.Items.Add('Выключить VPN')
    $script:miStatus = $menu.Items.Add('Статус...')
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $script:miFix = $menu.Items.Add('Аварийно выключить всю схему (VPN-FIX)...')
    $script:miDebug = $menu.Items.Add('Отладочный лог следующей сессии')
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $script:miExit = $menu.Items.Add('Выход (на VPN не влияет)')

    $script:miOn.Add_Click({ Start-TrayButton 'VPN-ON' })
    $script:miStatus.Add_Click({ Start-TrayButton 'VPN-STATUS' })
    $script:miOff.Add_Click({
        # Тихо, без консоли: vpn-off -Quiet сам запросит UAC, если без прав не выйдет.
        $p = Start-Process powershell.exe -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Quiet' -f (Join-Path $script:VpnClientDir 'vpn-off.ps1')) -WindowStyle Hidden -PassThru
        [void]$p.WaitForExit(60000)
        Update-TrayState
        if ($p.ExitCode -eq 0) { Write-TrayLog 'off: ok' } else { Write-TrayLog ('off: exit ' + $p.ExitCode) }
    })
    $script:miFix.Add_Click({
        $r = [System.Windows.Forms.MessageBox]::Show('Выключить всю схему VPN (задачи, TUN)?' + [char]10 + 'Рабочие домены останутся закрытыми. Включить обратно можно кнопкой VPN-ON.', 'VPN-FIX', 'YesNo', 'Warning')
        if ($r -eq 'Yes') { Start-TrayButton 'VPN-FIX' }
    })
    $script:miDebug.Add_Click({
        $flag = Join-Path $script:VpnWorkDir 'debug-next.flag'
        $item = $script:miDebug
        if ($item.Checked) { Remove-Item $flag -Force -ErrorAction SilentlyContinue; $item.Checked = $false }
        else { Set-Content -Path $flag -Value 'debug' -Encoding ascii; $item.Checked = $true }
    })
    $script:miExit.Add_Click({ $script:ctx.ExitThread() })
    $menu
}

# ---------- значок и меню ----------
$script:state = Get-VpnState
$script:tick = 0
$script:kind = ''          # цвет, который стоит в трее
$script:stable = ''        # состояние, о котором уже сообщили (или объявлять не нужно)
$script:cand = ''; $script:candN = 0; $script:candAge = 0; $script:flapTold = $false
$script:silent = $true     # первое подтверждённое состояние после запуска - не новость, если оно спокойное
$script:ConfirmPolls = 3   # три опроса подряд (около 6 с), прежде чем сообщить о состоянии
$script:notedNoToast = $false
$script:icons = @{}
$script:themeSig = Get-TrayThemeSig; $script:themeSigNow = $script:themeSig

$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Text = 'VPN'
Update-TrayIcons
$notify.Icon = $script:icons.off.Icon
$script:menu = New-TrayMenu
$notify.ContextMenuStrip = $script:menu
$notify.Add_Click({ param($s, $e) if ($e.Button -eq 'Left') { Start-TrayButton 'VPN-STATUS' } })

function Refresh-Tray {
    $h = Get-VpnHealth $script:state
    $notify.Text = Get-TrayTip $h
    $script:miOn.Enabled = -not $script:state.TunUp
    $script:miOff.Enabled = $script:state.TunUp
    if ($script:themeSigNow -ne $script:themeSig) { Update-TrayIcons }
    $step = Step-TrayState (Get-TrayKind $h)
    if ($null -ne $step.Icon) {
        $notify.Icon = $script:icons[$step.Icon].Icon
        Write-TrayLog ('kind -> ' + $step.Icon)
    }
    if ($null -ne $step.Toast) { Show-TrayNotice $step.Toast $h }
}

$script:stopFlag = Join-Path $script:VpnWorkDir 'tray.stop'
Remove-Item $script:stopFlag -Force -ErrorAction SilentlyContinue   # устаревший флаг, если трей не успел его забрать
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 3000
$timer.Add_Tick({
    try {
        if (Test-Path $script:stopFlag) {
            # Мягкая остановка (перезапуск после правок): значок снимается сам, без «мёртвого» в трее.
            Remove-Item $script:stopFlag -Force -ErrorAction SilentlyContinue
            Write-TrayLog 'tray stopped (tray.stop flag)'
            $script:ctx.ExitThread()
            return
        }
        Update-TrayState; Refresh-Tray
    } catch { Write-TrayLog ('tick error: ' + $_.Exception.Message) }
})
$script:ctx = New-Object System.Windows.Forms.ApplicationContext
$timer.Start()
Update-TrayState
$notify.Visible = $true   # показываем значок уже с готовой подсказкой (иначе её первый текст прилипает к имени значка)
Refresh-Tray
Write-TrayLog ('tray started; kind=' + $script:kind + '; icon ' + $script:iconSize + ' px')
try { [System.Windows.Forms.Application]::Run($script:ctx) } catch { Write-TrayLog ('tray crashed: ' + $_.Exception.Message) }
$timer.Stop()
$notify.Visible = $false
$notify.Dispose()
Remove-TrayIconSet $script:icons
Write-TrayLog 'tray exited'
