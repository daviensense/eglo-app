param([switch]$NoBrowser)

$ErrorActionPreference = "Stop"

$port = 8765
$prefix = "http://127.0.0.1:$port/"
$filePath = Join-Path $PSScriptRoot "index.html"

if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
    throw "Application file not found: $filePath"
}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add($prefix)

try {
    $listener.Start()
} catch {
    throw "Unable to start the local web server at $prefix. Close any other EGLO BLE test instance and try again. $($_.Exception.Message)"
}

Write-Host "EGLO BLE test is running at $prefix"
Write-Host "Control test: ${prefix}control.html"
Write-Host "Press Ctrl+C here to stop the local server."
if (-not $NoBrowser) {
    Write-Host "Opening Microsoft Edge."
    $edgePath = "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
    if (-not (Test-Path -LiteralPath $edgePath -PathType Leaf)) {
        $edgeCommand = Get-Command "msedge.exe" -ErrorAction SilentlyContinue
        if ($edgeCommand) {
            $edgePath = $edgeCommand.Source
        } else {
            $listener.Stop()
            $listener.Close()
            throw "Microsoft Edge was not found. Open $prefix manually in a Chromium browser with Web Bluetooth support."
        }
    }
    Start-Process -FilePath $edgePath -ArgumentList $prefix
}

try {
    while ($listener.IsListening) {
        $context = $listener.GetContext()
        try {
            $requestedFile = switch ($context.Request.Url.AbsolutePath) {
                "/" { $filePath }
                "/mesh-import.html" { Join-Path $PSScriptRoot "mesh-import.html" }
                "/control.html" { Join-Path $PSScriptRoot "control.html" }
                "/awox-protocol.js" { Join-Path $PSScriptRoot "awox-protocol.js" }
                "/ble-control.js" { Join-Path $PSScriptRoot "ble-control.js" }
                "/control.tests.html" { Join-Path $PSScriptRoot "control.tests.html" }
                default { $null }
            }
            if (-not $requestedFile -or $context.Request.HttpMethod -ne "GET") {
                $context.Response.StatusCode = 404
                $context.Response.Close()
                continue
            }

            $bytes = [System.IO.File]::ReadAllBytes($requestedFile)
            $context.Response.ContentType = if ([IO.Path]::GetExtension($requestedFile) -eq ".js") {
                "text/javascript; charset=utf-8"
            } else { "text/html; charset=utf-8" }
            $context.Response.ContentLength64 = $bytes.Length
            $context.Response.Headers.Add("Cache-Control", "no-store")
            $context.Response.Headers.Add("Referrer-Policy", "no-referrer")
            $context.Response.Headers.Add("X-Content-Type-Options", "nosniff")
            $context.Response.Headers.Add("Content-Security-Policy", "frame-ancestors 'none'")
            $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
            $context.Response.Close()
        } catch {
            if ($context.Response.OutputStream.CanWrite) {
                $context.Response.StatusCode = 500
                $context.Response.Close()
            }
            Write-Warning $_.Exception.Message
        }
    }
} finally {
    $listener.Stop()
    $listener.Close()
}
