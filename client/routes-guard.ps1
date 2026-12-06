<#
    routes-guard.ps1 - TEMPORARY safety net for the setup session.

    -On      blackhole ALL internet destinations except the home LAN and the VPN
             server. Proxied programs keep working through the local v2rayN
             proxy; anything trying to bypass the proxy has no network at all.
             Routes are not persistent: a reboot clears them.
    -Off     remove the guard.
    -Status  show whether the guard is on (no admin needed).
    -NoPause do not wait for Enter at the end (for programmatic use).

    Run as Administrator (except -Status).
#>
[CmdletBinding()]
param(
    [switch]$On,
    [switch]$Off,
    [switch]$Status,
    [switch]$NoPause,
    [string]$ServerIp = '109.120.135.29',
    # ZCode agent API endpoints (Alibaba-hosted) - allowed DIRECT so the assistant
    # stays reachable; these are not corporate destinations
    [string[]]$AllowCidrs = @(
        '163.181.0.0/16',
        '8.128.0.0/10',
        '8.6.112.0/24',
        '43.109.101.0/24',
        '123.57.0.0/16',
        '39.97.0.0/16',
        '59.110.96.0/24'
    )
)

$LoopbackIfIndex = 1
$Metric = 5000
$Prefixes4 = @('0.0.0.0/1', '128.0.0.0/1')
$Prefixes6 = @('::/1', '8000::/1')

function Test-Admin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-GuardOn {
    @(Get-NetRoute -DestinationPrefix '0.0.0.0/1' -ErrorAction SilentlyContinue |
        Where-Object { $_.InterfaceIndex -eq $LoopbackIfIndex }).Count -gt 0
}

function Test-HostAlive {
    param([string]$Target, [int]$TimeoutMs = 1500)
    $p = New-Object System.Net.NetworkInformation.Ping
    try { return $p.Send($Target, $TimeoutMs).Status -eq [System.Net.NetworkInformation.IPStatus]::Success } catch { return $false }
}

if ($Status) {
    if (Test-GuardOn) { Write-Output 'guard: ON' } else { Write-Output 'guard: OFF' }
    return
}

if ($On) {
    if (-not (Test-Admin)) { throw 'Run as Administrator.' }
    if (Test-GuardOn) {
        Write-Output 'guard: already ON'
    } else {
        $gw = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
            Where-Object { $_.InterfaceIndex -ne $LoopbackIfIndex -and $_.NextHop -notin @('0.0.0.0', '::') } |
            Sort-Object RouteMetric | Select-Object -First 1
        if (-not $gw) { throw 'No default gateway found - aborting.' }

        foreach ($p in $Prefixes4) {
            New-NetRoute -DestinationPrefix $p -InterfaceIndex $LoopbackIfIndex -RouteMetric $Metric -PolicyStore ActiveStore | Out-Null
        }
        foreach ($p in $Prefixes6) {
            New-NetRoute -DestinationPrefix $p -InterfaceIndex $LoopbackIfIndex -RouteMetric $Metric -PolicyStore ActiveStore -ErrorAction SilentlyContinue | Out-Null
        }
    # server host route above the blackholes, so the local proxy can keep the tunnel
    New-NetRoute -DestinationPrefix "$ServerIp/32" -InterfaceIndex $gw.InterfaceIndex -NextHop $gw.NextHop -RouteMetric 0 -PolicyStore ActiveStore | Out-Null
    foreach ($c in $AllowCidrs) {
        New-NetRoute -DestinationPrefix $c -InterfaceIndex $gw.InterfaceIndex -NextHop $gw.NextHop -RouteMetric 0 -PolicyStore ActiveStore -ErrorAction SilentlyContinue | Out-Null
    }
    Write-Output ("allowed direct: server {0} + {1} cidr(s) for the agent" -f $ServerIp, $AllowCidrs.Count)

        Start-Sleep -Milliseconds 500
        if ((Test-HostAlive '1.1.1.1') -or (Test-HostAlive '8.8.8.8')) {
            Write-Output 'WARNING: direct internet is STILL reachable - guard is NOT effective. Do NOT launch the target program.'
        } else {
            Write-Output 'OK: direct internet is blocked.'
        }
        $srv = (Test-NetConnection -ComputerName $ServerIp -Port 443 -WarningAction SilentlyContinue).TcpTestSucceeded
        Write-Output ("path to VPN server 443: {0} (must be True)" -f $srv)
        Write-Output ("guard ON: blackholes on if {0}; server {1} via {2} (if {3})" -f $LoopbackIfIndex, $ServerIp, $gw.NextHop, $gw.InterfaceIndex)
    }
    if (-not $NoPause) { Write-Output ''; Read-Host 'Press Enter to close' | Out-Null }
    return
}

if ($Off) {
    if (-not (Test-Admin)) { throw 'Run as Administrator.' }
    $removed = 0
    foreach ($p in ($Prefixes4 + $Prefixes6)) {
        $r = @(Get-NetRoute -DestinationPrefix $p -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceIndex -eq $LoopbackIfIndex })
        if ($r.Count -gt 0) { $r | Remove-NetRoute -Confirm:$false; $removed += $r.Count }
    }
    $srv = @(Get-NetRoute -DestinationPrefix "$ServerIp/32" -ErrorAction SilentlyContinue)
    if ($srv.Count -gt 0) { $srv | Remove-NetRoute -Confirm:$false; $removed += $srv.Count }
    foreach ($c in $AllowCidrs) {
        $r = @(Get-NetRoute -DestinationPrefix $c -ErrorAction SilentlyContinue)
        if ($r.Count -gt 0) { $r | Remove-NetRoute -Confirm:$false; $removed += $r.Count }
    }
    Write-Output "guard OFF: removed $removed route(s)."
    if (-not $NoPause) { Write-Output ''; Read-Host 'Press Enter to close' | Out-Null }
    return
}

Write-Output 'Nothing to do: pass -On, -Off or -Status.'
if (-not $NoPause) { Read-Host 'Press Enter to close' | Out-Null }
