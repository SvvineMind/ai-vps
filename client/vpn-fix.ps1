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

    Запуск: двойной клик по VPN-FIX.cmd (в окне UAC нажать "Да").
    Ключ -UnblockHosts: снять блокировку доменов в hosts принудительно.
    Подробный лог пишется рядом: VPN-fix.log
#>
param([switch]$UnblockHosts)
$ErrorActionPreference = 'Continue'

$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $IsAdmin) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -NoExit -File "{0}"' -f $PSCommandPath)
    exit
}

$Log = Join-Path (Split-Path $PSCommandPath) 'VPN-fix.log'
try { Start-Transcript -Path $Log -Force | Out-Null } catch { }

Write-Host '== VPN-FIX: аварийное выключение схемы ai-vps ==' -ForegroundColor Cyan

# --- 1. Задачи планировщика ---
foreach ($name in 'ai-vps-tun', 'ai-vps-watchdog', 'ai-vps-pac') {
    $t = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if ($t) {
        Disable-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue | Out-Null
        Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        $st = (Get-ScheduledTask -TaskName $name).State
        Write-Host ("[1] задача '{0}': остановлена и отключена (сейчас: {1})" -f $name, $st)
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
    'code.claude.com', 'api.anthropic.com', 's-cdn.anthropic.com', 'assets-proxy.anthropic.com')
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
    if (Update-HostsBlock -Block $false) { Write-Host '[4] hosts: блокировка снята (ключ -UnblockHosts)' }
} elseif (-not $tunUp) {
    if (Update-HostsBlock -Block $true) {
        Write-Host '[4] hosts: корпоративные домены ЗАБЛОКИРОВАНЫ (проверено: 7 строк на месте)' -ForegroundColor Yellow
    }
} elseif ($tunUp) {
    if (Update-HostsBlock -Block $false) { Write-Host '[4] hosts: домены разблокированы (TUN работает)' }
}
if (-not $UnblockHosts -and -not $tunUp) {
    $cnt = @(Get-Content $HostsPath -ErrorAction SilentlyContinue | Where-Object { $_ -like "*$Marker*" }).Count
    if ($cnt -ne (1 + $Domains.Count)) {
        Write-Host ('[4] ВНИМАНИЕ: hosts недописан ({0} из {1} строк). Файл был занят - запусти VPN-FIX ещё раз.' -f $cnt, (1 + $Domains.Count)) -ForegroundColor Red
    }
}

Write-Host ''
Write-Host 'ГОТОВО. Схема ai-vps выключена и сама не запустится.' -ForegroundColor Green
Write-Host 'Брандмауэр, v2rayN и hosts (кроме п.4) не тронуты.'
Write-Host 'Это окно можно закрыть.'

try { Stop-Transcript | Out-Null } catch { }
