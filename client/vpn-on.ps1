<#
    vpn-on.ps1 - ручной запуск TUN-сессии (кнопка VPN-ON.cmd на рабочем столе).

    Запускает задачу 'ai-vps-tun'. Задача сама проверит, что v2rayN жив
    (socks 127.0.0.1:10808); если v2rayN не отвечает - ничего не запустит,
    интернет не тронется. Пока TUN поднят, корпоративные домены ходят через
    VPN, всё остальное - напрямую.

    Выключение сессии: Stop-ScheduledTask ai-vps-tun (сторож тут же заблокирует
    корпоративные домены в hosts). Полное выключение схемы: VPN-FIX.cmd.
#>
$ErrorActionPreference = 'Continue'
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -NoExit -File "{0}"' -f $PSCommandPath)
    exit
}

Write-Host '== VPN-ON: ручной запуск TUN-сессии ==' -ForegroundColor Cyan

$upstream = $false
try {
    $c = New-Object System.Net.Sockets.TcpClient
    $ar = $c.BeginConnect('127.0.0.1', 10808, $null, $null)
    $ok = $ar.AsyncWaitHandle.WaitOne(700)
    $upstream = $ok -and $c.Connected
    $c.Close()
} catch { $upstream = $false }

if (-not $upstream) {
    Write-Host 'v2rayN не отвечает (socks 127.0.0.1:10808 мёртв) - TUN не запускается.' -ForegroundColor Yellow
    Write-Host 'Запусти v2rayN и нажми эту кнопку ещё раз. Интернет не тронут.'
    try { Stop-Transcript | Out-Null } catch { }
    return
}

Start-ScheduledTask -TaskName 'ai-vps-tun' -ErrorAction SilentlyContinue
Write-Host 'Запуск отправлен: задача ждёт живой v2rayN и поднимает TUN (до 120 с ожидания)...'
Start-Sleep -Seconds 10

$st = (Get-ScheduledTask -TaskName 'ai-vps-tun' -ErrorAction SilentlyContinue).State
$ad = Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'singbox_tun' }
Write-Host ("задача ai-vps-tun:   {0}" -f $st)
Write-Host ("адаптер singbox_tun: {0}" -f $(if ($ad) { $ad.Status } else { 'ещё нет (проверь через ~15 с или смотри %TEMP%\tunsb\tun-start.log)' }))

Write-Host ''
Write-Host 'Выключить сессию: в любом PowerShell - Stop-ScheduledTask ai-vps-tun' -ForegroundColor Yellow
Write-Host '(сторож тут же заблокирует корпоративные домены в hosts; остальной интернет не тронется)'
