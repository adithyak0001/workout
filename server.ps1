# server.ps1 - Raw TCP Socket HTTP Server
# This uses TcpListener instead of HttpListener to accept ANY hostname,
# which fixes the "Bad Request - Invalid Hostname" error when using tunnels.

$port = 8080
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $port)

try {
    $listener.Start()
    Write-Host "===============================================" -ForegroundColor Cyan
    Write-Host "  WORKOUT TRACKER LOCAL SERVER ACTIVE  " -ForegroundColor Green
    Write-Host "  URL: http://localhost:$port/  " -ForegroundColor Yellow
    Write-Host "  Accepts ANY hostname (tunnel-safe)  " -ForegroundColor Yellow
    Write-Host "  Press Ctrl+C in this terminal to stop server  " -ForegroundColor Cyan
    Write-Host "===============================================" -ForegroundColor Cyan
} catch {
    Write-Error $_.Exception.Message
    Exit
}

$dbPath = Join-Path $PSScriptRoot "db.json"
$historyPath = Join-Path $PSScriptRoot "history.json"

# Initialize databases if they don't exist
if (-not (Test-Path $dbPath)) {
    Set-Content -Path $dbPath -Value "{}" -Encoding utf8
}
if (-not (Test-Path $historyPath)) {
    Set-Content -Path $historyPath -Value "[]" -Encoding utf8
}

function Send-Response {
    param(
        [System.Net.Sockets.NetworkStream]$stream,
        [int]$statusCode,
        [string]$statusText,
        [string]$contentType,
        [byte[]]$bodyBytes
    )
    
    $headerStr = "HTTP/1.1 $statusCode $statusText`r`n"
    $headerStr += "Content-Type: $contentType`r`n"
    $headerStr += "Content-Length: $($bodyBytes.Length)`r`n"
    $headerStr += "Access-Control-Allow-Origin: *`r`n"
    $headerStr += "Access-Control-Allow-Headers: Content-Type, X-Requested-With`r`n"
    $headerStr += "Access-Control-Allow-Methods: GET, POST, OPTIONS`r`n"
    $headerStr += "Connection: close`r`n"
    $headerStr += "`r`n"
    
    $headerBytes = [System.Text.Encoding]::UTF8.GetBytes($headerStr)
    $stream.Write($headerBytes, 0, $headerBytes.Length)
    if ($bodyBytes.Length -gt 0) {
        $stream.Write($bodyBytes, 0, $bodyBytes.Length)
    }
    $stream.Flush()
}

function Send-Text {
    param(
        [System.Net.Sockets.NetworkStream]$stream,
        [int]$statusCode,
        [string]$statusText,
        [string]$contentType,
        [string]$body
    )
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($body)
    Send-Response -stream $stream -statusCode $statusCode -statusText $statusText -contentType $contentType -bodyBytes $bodyBytes
}

try {
    while ($true) {
        $client = $listener.AcceptTcpClient()
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        
        try {
            # Read raw HTTP request
            $buffer = New-Object byte[] 65536
            $totalRead = 0
            $headerEnd = -1
            
            # Read until we find the end of headers
            while ($headerEnd -lt 0 -and $totalRead -lt $buffer.Length) {
                $bytesRead = $stream.Read($buffer, $totalRead, [Math]::Min(4096, $buffer.Length - $totalRead))
                if ($bytesRead -eq 0) { break }
                $totalRead += $bytesRead
                
                # Check for end of headers
                $rawStr = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $totalRead)
                $headerEnd = $rawStr.IndexOf("`r`n`r`n")
                
                if ($headerEnd -ge 0) { break }
            }
            
            if ($totalRead -eq 0) {
                $client.Close()
                continue
            }
            
            $rawRequest = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $totalRead)
            
            # Parse the HTTP request line
            $lines = $rawRequest -split "`r`n"
            if ($lines.Length -lt 1) {
                $client.Close()
                continue
            }
            
            $requestLine = $lines[0]
            $parts = $requestLine -split " "
            if ($parts.Length -lt 2) {
                $client.Close()
                continue
            }
            
            $method = $parts[0]
            $urlPath = $parts[1]
            
            # Remove query string
            if ($urlPath.Contains("?")) {
                $urlPath = $urlPath.Split("?")[0]
            }
            
            # Parse Content-Length header for POST body reading
            $contentLength = 0
            foreach ($line in $lines) {
                if ($line -match "^Content-Length:\s*(\d+)") {
                    $contentLength = [int]$Matches[1]
                }
            }
            
            # Extract body (data after headers)
            $body = ""
            if ($headerEnd -ge 0 -and $contentLength -gt 0) {
                $bodyStart = $headerEnd + 4  # Skip the \r\n\r\n
                $bodyBytesRead = $totalRead - $bodyStart
                
                # Read remaining body bytes if needed
                while ($bodyBytesRead -lt $contentLength -and $totalRead -lt $buffer.Length) {
                    $bytesRead = $stream.Read($buffer, $totalRead, [Math]::Min(4096, $buffer.Length - $totalRead))
                    if ($bytesRead -eq 0) { break }
                    $totalRead += $bytesRead
                    $bodyBytesRead += $bytesRead
                }
                
                $fullRaw = [System.Text.Encoding]::UTF8.GetString($buffer, 0, $totalRead)
                $body = $fullRaw.Substring($bodyStart)
            }
            
            Write-Host "[$((Get-Date).ToString("HH:mm:ss"))] $method $urlPath" -ForegroundColor DarkGray

            # OPTIONS preflight
            if ($method -eq "OPTIONS") {
                Send-Text -stream $stream -statusCode 200 -statusText "OK" -contentType "text/plain" -body ""
            }
            # Serve index.html
            elseif ($urlPath -eq "/" -or $urlPath -eq "/index.html") {
                $indexPath = Join-Path $PSScriptRoot "index.html"
                if (Test-Path $indexPath) {
                    $htmlBytes = [System.IO.File]::ReadAllBytes($indexPath)
                    Send-Response -stream $stream -statusCode 200 -statusText "OK" -contentType "text/html; charset=utf-8" -bodyBytes $htmlBytes
                } else {
                    Send-Text -stream $stream -statusCode 404 -statusText "Not Found" -contentType "text/plain" -body "index.html not found"
                }
            }
            # GET /api/state
            elseif ($urlPath -eq "/api/state" -and $method -eq "GET") {
                $data = Get-Content -Path $dbPath -Raw -Encoding utf8
                if ([string]::IsNullOrWhiteSpace($data)) { $data = "{}" }
                Send-Text -stream $stream -statusCode 200 -statusText "OK" -contentType "application/json; charset=utf-8" -body $data
            }
            # POST /api/state
            elseif ($urlPath -eq "/api/state" -and $method -eq "POST") {
                try {
                    $null = ConvertFrom-Json $body -ErrorAction Stop
                    Set-Content -Path $dbPath -Value $body -Encoding utf8
                    Send-Text -stream $stream -statusCode 200 -statusText "OK" -contentType "application/json" -body '{"status":"success"}'
                } catch {
                    Send-Text -stream $stream -statusCode 400 -statusText "Bad Request" -contentType "application/json" -body '{"status":"error","message":"Invalid JSON"}'
                }
            }
            # GET /api/history
            elseif ($urlPath -eq "/api/history" -and $method -eq "GET") {
                $data = Get-Content -Path $historyPath -Raw -Encoding utf8
                if ([string]::IsNullOrWhiteSpace($data)) { $data = "[]" }
                Send-Text -stream $stream -statusCode 200 -statusText "OK" -contentType "application/json; charset=utf-8" -body $data
            }
            # POST /api/history
            elseif ($urlPath -eq "/api/history" -and $method -eq "POST") {
                try {
                    $incoming = ConvertFrom-Json $body -ErrorAction Stop
                    
                    # Check if incoming is an array (overwrite) or single object (append)
                    $isArray = $body.TrimStart().StartsWith("[")
                    
                    if ($isArray) {
                        # Overwrite entire history (used for deleting sessions)
                        Set-Content -Path $historyPath -Value $body -Encoding utf8
                    } else {
                        # Append single session
                        $existingRaw = Get-Content -Path $historyPath -Raw -Encoding utf8
                        if ([string]::IsNullOrWhiteSpace($existingRaw) -or $existingRaw.Trim() -eq "[]") {
                            # First entry - wrap in array
                            $newHistory = "[$body]"
                        } else {
                            # Append to existing array
                            $trimmed = $existingRaw.Trim()
                            # Remove trailing ]
                            $withoutClose = $trimmed.Substring(0, $trimmed.Length - 1)
                            $newHistory = "$withoutClose,$body]"
                        }
                        Set-Content -Path $historyPath -Value $newHistory -Encoding utf8
                    }
                    
                    Send-Text -stream $stream -statusCode 200 -statusText "OK" -contentType "application/json" -body '{"status":"success"}'
                } catch {
                    Write-Host "Error saving history: $_" -ForegroundColor Red
                    Send-Text -stream $stream -statusCode 400 -statusText "Bad Request" -contentType "application/json" -body '{"status":"error","message":"Invalid JSON"}'
                }
            }
            # POST /api/reset
            elseif ($urlPath -eq "/api/reset" -and $method -eq "POST") {
                Set-Content -Path $dbPath -Value "{}" -Encoding utf8
                Set-Content -Path $historyPath -Value "[]" -Encoding utf8
                Send-Text -stream $stream -statusCode 200 -statusText "OK" -contentType "application/json" -body '{"status":"success"}'
            }
            # favicon.ico
            elseif ($urlPath -eq "/favicon.ico") {
                Send-Text -stream $stream -statusCode 204 -statusText "No Content" -contentType "text/plain" -body ""
            }
            else {
                Send-Text -stream $stream -statusCode 404 -statusText "Not Found" -contentType "text/plain" -body "Not Found"
            }
        }
        catch {
            # Silently handle client disconnects
        }
        finally {
            $stream.Close()
            $client.Close()
        }
    }
}
catch {
    Write-Host "Server error: $_" -ForegroundColor Red
}
finally {
    $listener.Stop()
    Write-Host "Server stopped." -ForegroundColor Red
}
