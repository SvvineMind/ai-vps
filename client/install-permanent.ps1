<#
    install-permanent.ps1 - регистрирует три задачи постоянной схемы:

      ai-vps-tun       одноразовый запуск sing-box TUN (tun-start.ps1). БЕЗ триггера:
                       стартует ТОЛЬКО вручную кнопкой VPN-ON.cmd (урок 2026-12-06:
                       всегда-включённый TUN недопустим). Стартует только при живом
                       апстриме socks 127.0.0.1:10808 (v2rayN); ждёт до 120 с, иначе
                       выходит, ничего не запуская. Никакого перезапуска.
      ai-vps-watchdog  сторож (watchdog-hosts.ps1), при входе в систему: hosts kill
                       switch (без VPN домены заблокированы), стоп TUN при смерти
                       апстрима. Перезапускать TUN сторож права не имеет.
      ai-vps-pac       локальный HTTP-хостинг PAC-файла (pac-server.ps1), при входе:
                       Chromium НЕ читает PAC по file:// (грабля №36), поэтому PAC
                       отдаётся по http://127.0.0.1:8085. Слушает только localhost.

    Задачи скрытные, высшие права. Брандмауэр не трогается.
    Выключить навсегда: VPN-FIX.cmd на рабочем столе (отключает обе задачи).
    Запуск: от администратора.
#>
[CmdletBinding()]
param(
    [string]$ClientDir = 'C:\Users\mestr\Documents\AI\AI VPS\client',
    [string]$BinDir = 'C:\Users\mestr\Downloads\v2rayN-windows-64\v2rayN-windows-64\bin\sing_box'
)

$ErrorActionPreference = 'Stop'
$InstallLog = "$env:TEMP\tunsb\install.log"
"$(Get-Date -Format o) install started" | Out-File -FilePath $InstallLog -Append -Encoding utf8
try {
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run as Administrator.'
}

$sb = $null
foreach ($n in 'sing-box.exe', 'sing-box-1.exe') {
    $p = Join-Path $BinDir $n
    if (Test-Path $p) { $sb = $p; break }
}
if (-not $sb) { throw "sing-box binary not found in $BinDir" }
Write-Output "sing-box binary: $sb"

$cfg = Join-Path $ClientDir 'singbox-tun.json'
Write-Output 'Validating sing-box config...'
& $sb check -c $cfg
if ($LASTEXITCODE -ne 0) { throw 'Config check failed.' }

$trigger = New-ScheduledTaskTrigger -AtLogOn
$principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest

$settingsTun = New-ScheduledTaskSettingsSet `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

$settingsDog = New-ScheduledTaskSettingsSet `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

#RestartCount у pac-сервера как у сторожа: падение powershell не должно молча убить
#роутинг браузера; сервер - статика (отдаёт один файл), расширять аварию не может,
#VPN-FIX гасит пару Disable->Stop. Не TUN - правило "никакого self-heal" его не касалось.
$settingsPac = New-ScheduledTaskSettingsSet `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

foreach ($name in 'ai-vps-tun', 'ai-vps-watchdog', 'ai-vps-pac') {
    $existing = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if ($existing) { Unregister-ScheduledTask -TaskName $name -Confirm:$false }
}

$actionTun = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ClientDir\tun-start.ps1`"" `
    -WorkingDirectory $ClientDir
Register-ScheduledTask -TaskName 'ai-vps-tun' -Action $actionTun `
    -Settings $settingsTun -Principal $principal -Description 'ai-vps scoped TUN (manual start via VPN-ON.cmd)' | Out-Null

$actionDog = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ClientDir\watchdog-hosts.ps1`"" `
    -WorkingDirectory $ClientDir
Register-ScheduledTask -TaskName 'ai-vps-watchdog' -Action $actionDog -Trigger $trigger `
    -Settings $settingsDog -Principal $principal -Description 'ai-vps supervisor + hosts kill switch' | Out-Null

$actionPac = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ClientDir\pac-server.ps1`"" `
    -WorkingDirectory $ClientDir
Register-ScheduledTask -TaskName 'ai-vps-pac' -Action $actionPac -Trigger $trigger `
    -Settings $settingsPac -Principal $principal -Description 'ai-vps local HTTP PAC server (Chromium ignores file:// PAC)' | Out-Null

Write-Output 'Starting watchdog and PAC-server tasks (TUN task stays idle - manual start via VPN-ON.cmd)...'
Start-ScheduledTask -TaskName 'ai-vps-watchdog'
Start-ScheduledTask -TaskName 'ai-vps-pac'
Start-Sleep -Seconds 6

$dog = Get-ScheduledTask -TaskName 'ai-vps-watchdog'
$tun = Get-ScheduledTask -TaskName 'ai-vps-tun'
$pac = Get-ScheduledTask -TaskName 'ai-vps-pac'
Write-Output ("ai-vps-watchdog state: {0}" -f $dog.State)
Write-Output ("ai-vps-tun state:      {0}   (Ready = ждёт ручного запуска кнопкой VPN-ON.cmd)" -f $tun.State)
Write-Output ("ai-vps-pac state:      {0}" -f $pac.State)

# --- встроенный контрольный тест киллсвитча: поднять TUN -> погасить -> hosts снова заблокирован ---
Write-Output ''
Write-Output 'Kill switch self-test...'
# Ожидаемое число строк guard = 1 маркер + домены из единого источника (не хардкод!)
$DomainFile = Join-Path $ClientDir 'corporate-domains.txt'
$expected = 17
if (Test-Path $DomainFile) {
    $d = @(Get-Content $DomainFile -ErrorAction SilentlyContinue | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' } | ForEach-Object { $_.Trim() })
    if ($d.Count -gt 0) { $expected = 1 + $d.Count }
}
$socksOk = $false
try {
    $c = New-Object System.Net.Sockets.TcpClient
    $ar = $c.BeginConnect('127.0.0.1', 10808, $null, $null)
    $socksOk = $ar.AsyncWaitHandle.WaitOne(700) -and $c.Connected
    $c.Close()
} catch { $socksOk = $false }
$testUp = $false; $testBlock = $false
if ($socksOk) {
    Start-ScheduledTask -TaskName 'ai-vps-tun'
    foreach ($i in 1..12) {
        Start-Sleep -Seconds 2
        $a = Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'singbox_tun' -and $_.Status -eq 'Up' }
        if ($a) { $testUp = $true; break }
    }
    Write-Output ("  TUN поднялся: {0}" -f $testUp)
    Stop-ScheduledTask -TaskName 'ai-vps-tun'
    foreach ($i in 1..6) {
        Start-Sleep -Seconds 2
        $n = @(Get-Content "$env:SystemRoot\System32\drivers\etc\hosts" -ErrorAction SilentlyContinue | Where-Object { $_ -like '*ai-vps corporate guard*' }).Count
        if ($n -eq $expected) { $testBlock = $true; break }
    }
    Write-Output ("  hosts закрылись ({0}/{1}): {2}" -f $expected, $expected, $testBlock)
    if ($testUp -and $testBlock) {
        Write-Output '  KILL SWITCH TEST: PASS' -ForegroundColor Green
        "$(Get-Date -Format o) kill switch test: PASS" | Out-File -FilePath $InstallLog -Append -Encoding utf8
    } else {
        Write-Output '  KILL SWITCH TEST: FAIL - смотри логи' -ForegroundColor Red
        "$(Get-Date -Format o) kill switch test: FAIL (up=$testUp block=$testBlock)" | Out-File -FilePath $InstallLog -Append -Encoding utf8
    }
    Write-Output '  (TUN оставлен выключенным - включается кнопкой VPN-ON.cmd)'
} else {
    Write-Output '  SKIP: v2rayN не отвечает (socks 10808) - запусти v2rayN и прогони тест вручную.'
}

Write-Output ''
Write-Output 'Готово. Навсегда выключить: VPN-FIX.cmd. Запустить TUN-сессию: VPN-ON.cmd.'
"$(Get-Date -Format o) install finished OK" | Out-File -FilePath $InstallLog -Append -Encoding utf8
} catch {
    "$(Get-Date -Format o) INSTALL FAILED: $($_ | Out-String)" | Out-File -FilePath $InstallLog -Append -Encoding utf8
    Write-Output "INSTALL FAILED - see $InstallLog"
    Read-Host 'Press Enter to close' | Out-Null
}
