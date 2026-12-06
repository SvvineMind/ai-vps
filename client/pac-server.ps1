<#
    pac-server.ps1 - локальный HTTP-хостинг PAC-файла.
    Зачем: Chromium (браузер и корпоративная программа) НЕ читает PAC по file:// -
    только по http(s). Без PAC браузер идёт напрямую и упирается в hosts-блок
    0.0.0.0 (fail-closed), вместо того чтобы вести claude-домены в socks 10808.
    Слушает только 127.0.0.1:8085 (наружу не светит), отдаёт системный PAC-файл
    с Content-Type application/x-ns-proxy-autoconfig (Chromium требует его).
    Запускается задачей планировщика ai-vps-pac (AtLogOn, без лимита времени).
    Fail-safe: сервер умер -> браузер уходит в DIRECT -> hosts 0.0.0.0 блокирует
    корпоративные домены (kill switch не проседает); всё остальное всегда DIRECT.
#>
$ErrorActionPreference = 'Stop'
$log = "$env:TEMP\tunsb\pac-server.log"
function Log($m) { "$(Get-Date -Format o) $m" | Out-File -FilePath $log -Append -Encoding utf8 }

$PacPath = 'C:\Users\mestr\.ai-vps\ai-vps.pac'
if (-not (Test-Path $PacPath)) { Log "FATAL: PAC file missing: $PacPath"; exit 1 }

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 8085)
try { $listener.Start() } catch { Log "FATAL: $($_.Exception.Message)"; exit 1 }
Log "listening 127.0.0.1:8085 -> $PacPath"

while ($true) {
    try {
        $client = $listener.AcceptTcpClient()
        $client.Client.ReceiveTimeout = 5000
        $stream = $client.GetStream()
        $buf = New-Object byte[] 8192
        $null = $stream.Read($buf, 0, 8192)
        $pac = [System.IO.File]::ReadAllText($PacPath)
        $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($pac)
        $head = "HTTP/1.0 200 OK`r`nContent-Type: application/x-ns-proxy-autoconfig`r`nContent-Length: $($bodyBytes.Length)`r`nConnection: close`r`n`r`n"
        $headBytes = [System.Text.Encoding]::ASCII.GetBytes($head)
        $stream.Write($headBytes, 0, $headBytes.Length)
        $stream.Write($bodyBytes, 0, $bodyBytes.Length)
        $stream.Flush()
        $stream.Close(); $client.Close()
    } catch { Log "req error: $($_.Exception.Message)"; try { $client.Close() } catch {} }
}
