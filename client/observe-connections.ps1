<#
    observe-connections.ps1 - log all TCP connections with process names.

    Every IntervalSec seconds it snapshots Get-NetTCPConnection and appends
    "time;process;pid;state;remote" lines to %TEMP%\observe-log.csv, including
    connections to the local proxy port (default 10808) - they show that a
    program honors the system proxy. Blocked direct attempts show up as
    SynSent with real remote IPs. Runs Minutes (default 8), no admin needed.
#>
[CmdletBinding()]
param(
    [int]$Minutes = 8,
    [int]$IntervalSec = 2,
    [int]$ProxyPort = 10808,
    [string]$OutFile = "$env:TEMP\observe-log.csv"
)

"start=$(Get-Date -Format o); minutes=$Minutes; interval=${IntervalSec}s; proxy_port=$ProxyPort" |
    Out-File -FilePath $OutFile -Encoding utf8
$deadline = (Get-Date).AddMinutes($Minutes)
Write-Output "Logging to $OutFile for $Minutes minutes. Leave this window open."

$procNames = @{}
function Get-ProcName {
    param([int]$Id)
    if (-not $procNames.ContainsKey($Id)) {
        $pr = Get-Process -Id $Id -ErrorAction SilentlyContinue
        $procNames[$Id] = if ($pr) { $pr.ProcessName } else { "pid$Id" }
    }
    $procNames[$Id]
}

while ((Get-Date) -lt $deadline) {
    $conns = Get-NetTCPConnection -ErrorAction SilentlyContinue | Where-Object {
        $_.RemotePort -eq $ProxyPort -or (
            $_.RemoteAddress -notin @('127.0.0.1', '::1', '0.0.0.0', '::') -and
            $_.RemoteAddress -notmatch '^127\.'
        )
    }
    foreach ($c in $conns) {
        "{0};{1};{2};{3};{4}:{5}" -f (Get-Date -Format 'HH:mm:ss'),
            (Get-ProcName -Id $c.OwningProcess), $c.OwningProcess, $c.State,
            $c.RemoteAddress, $c.RemotePort |
            Out-File -FilePath $OutFile -Append -Encoding utf8
    }
    Start-Sleep -Seconds $IntervalSec
}

Write-Output "Done. Log at $OutFile"
Read-Host 'Press Enter to close' | Out-Null
