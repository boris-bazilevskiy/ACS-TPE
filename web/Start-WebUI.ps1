#requires -Version 7.2
<#
.SYNOPSIS
  Starts the local ACS → Teams Phone Extensibility assessment and migration web UI.
.DESCRIPTION
  Runs on this machine only (127.0.0.1). The API is protected by a random per-session token that is
  passed in the URL fragment and checked on every API call, and by a Host header check that blocks
  DNS rebinding. Assessments run in a separate pwsh process using the same read-only scripts as the
  command line. Live provisioning requires confirmation of an exact successful migration preview.
.EXAMPLE
  ./web/Start-WebUI.ps1
.EXAMPLE
  ./web/Start-WebUI.ps1 -Port 8750 -NoBrowser
#>
[CmdletBinding()]
param(
    [int]$Port = 8743,
    [switch]$NoBrowser
)
$ErrorActionPreference = 'Stop'
if (!(Get-Module -ListAvailable Pode)) {
    throw 'The Pode module is required. Install it with: Install-Module Pode -Scope CurrentUser'
}
Import-Module Pode
$root = Split-Path -Parent $PSScriptRoot

# Fail early with a clear message if another process (often an earlier web UI) already uses the port.
$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $Port)
try { $probe.Start() }
catch {
    Write-Host "Port $Port on 127.0.0.1 is already in use." -ForegroundColor Red
    Write-Host 'An earlier web UI may still be running: stop it with Ctrl+C in its window, or start this one on another port:'
    Write-Host "  ./web/Start-WebUI.ps1 -Port $($Port + 1)"
    if ($IsMacOS -or $IsLinux) { Write-Host "To see what holds the port: lsof -nP -iTCP:$Port -sTCP:LISTEN" }
    exit 1
}
finally { $probe.Stop() }
$token = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(24)).ToLowerInvariant()
$url = "http://127.0.0.1:$Port/#token=$token"

Write-Host ''
Write-Host 'ACS → Teams Phone Extensibility toolkit – local web UI' -ForegroundColor Cyan
Write-Host "Open: $url" -ForegroundColor Green
Write-Host 'The link contains this session''s access token. Do not share it. Press Ctrl+C to stop.'
Write-Host ''

if (!$NoBrowser) {
    # Open the browser once the port is listening.
    $null = Start-ThreadJob -ArgumentList $Port, $url -ScriptBlock {
        param($p, $u)
        for ($i = 0; $i -lt 60; $i++) {
            try { $c = [Net.Sockets.TcpClient]::new('127.0.0.1', $p); $c.Dispose(); break } catch { Start-Sleep -Milliseconds 500 }
        }
        if ($IsMacOS) { & open $u } elseif ($IsWindows) { Start-Process $u } else { & xdg-open $u }
    }
}

Start-PodeServer -Threads 4 -ScriptBlock {
    Add-PodeEndpoint -Address 127.0.0.1 -Port $Port -Protocol Http
    $terminalLog = if (Get-Command New-PodeLogTerminalMethod -ErrorAction SilentlyContinue) { New-PodeLogTerminalMethod } else { New-PodeLoggingMethod -Terminal }
    $terminalLog | Enable-PodeErrorLogging

    Set-PodeState -Name Root -Value $root | Out-Null
    Set-PodeState -Name Token -Value $token | Out-Null
    Set-PodeState -Name Port -Value $Port | Out-Null

    foreach ($m in 'MigrationToolkit', 'D365Topology', 'TeamsReadiness', 'MigrationPlan', 'LicenseReadiness', 'AssessmentRunner', 'TpeProvisioning') {
        Import-PodeModule -Path (Join-Path $root "src/$m.psm1")
    }
    Import-PodeModule -Path (Join-Path $root 'web/WebUI.psm1')

    # Local-only guard: correct Host header (blocks DNS rebinding) and, for the API, the session token.
    Add-PodeMiddleware -Name LocalGuard -ScriptBlock {
        $port = Get-PodeState -Name Port
        $hostHeader = [string](Get-PodeHeader -Name Host)
        if ($hostHeader -notin @("127.0.0.1:$port", "localhost:$port")) {
            Set-PodeResponseStatus -Code 403 -NoErrorPage
            return $false
        }
        Add-PodeHeader -Name 'X-Content-Type-Options' -Value 'nosniff'
        Add-PodeHeader -Name 'Referrer-Policy' -Value 'no-referrer'
        Add-PodeHeader -Name 'Content-Security-Policy' -Value "default-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'"
        if ($WebEvent.Path -like '/api/*') {
            $sent = [string](Get-PodeHeader -Name 'X-Session-Token')
            $expected = [string](Get-PodeState -Name Token)
            if (!$sent -or -not [Security.Cryptography.CryptographicOperations]::FixedTimeEquals(
                    [Text.Encoding]::UTF8.GetBytes($sent), [Text.Encoding]::UTF8.GetBytes($expected))) {
                Write-PodeJsonResponse -StatusCode 401 -Value @{ error = 'Missing or invalid session token. Open the link printed by Start-WebUI.ps1.' }
                return $false
            }
        }
        return $true
    }

    Add-PodeStaticRoute -Path '/' -Source (Join-Path $root 'web/public') -Defaults @('index.html')

    # Each route maps ArgumentException to 400 (bad input) and anything else to 500.
    Add-PodeRoute -Method Get -Path '/api/info' -ScriptBlock {
        $mods = foreach ($n in 'MicrosoftTeams', 'Microsoft.Graph.Authentication', 'Az.Accounts', 'Az.EventGrid') {
            $m = Get-Module -ListAvailable $n | Sort-Object Version -Descending | Select-Object -First 1
            @{ name = $n; version = if ($m) { $m.Version.ToString() } else { $null } }
        }
        Write-PodeJsonResponse -Value @{ toolkitRoot = (Get-PodeState -Name Root); pwsh = $PSVersionTable.PSVersion.ToString(); modules = @($mods) }
    }

    Add-PodeRoute -Method Get -Path '/api/configs' -ScriptBlock {
        try { Write-PodeJsonResponse -Value (Get-ConfigList (Get-PodeState -Name Root)) -Depth 10 }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Post -Path '/api/configs' -ScriptBlock {
        try {
            $b = ConvertFrom-RequestBody $WebEvent.Request.Body
            $name = New-ConfigFromTemplate (Get-PodeState -Name Root) ([string]$b.name) ([string]$b.template)
            Write-PodeJsonResponse -Value @{ name = $name }
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Get -Path '/api/configs/:name' -ScriptBlock {
        try {
            $d = Get-ConfigDetail (Get-PodeState -Name Root) $WebEvent.Parameters['name']
            if (!$d) { Write-PodeJsonResponse -StatusCode 404 -Value @{ error = 'Config not found' } } else { Write-PodeJsonResponse -Value $d -Depth 20 }
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Put -Path '/api/configs/:name' -ScriptBlock {
        try {
            $b = ConvertFrom-RequestBody $WebEvent.Request.Body
            Write-PodeJsonResponse -Value (Save-Config (Get-PodeState -Name Root) $WebEvent.Parameters['name'] $b) -Depth 20
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }

    Add-PodeRoute -Method Get -Path '/api/runs' -ScriptBlock {
        try { Write-PodeJsonResponse -Value @{ runs = @(Get-RunList (Get-PodeState -Name Root) | Where-Object kind -NE 'Migration') } -Depth 5 }
        catch { Write-PodeJsonResponse -StatusCode 500 -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Get -Path '/api/migration' -ScriptBlock {
        try { Write-PodeJsonResponse -Value (Get-MigrationOverview (Get-PodeState -Name Root)) -Depth 10 }
        catch { Write-PodeJsonResponse -StatusCode 500 -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Post -Path '/api/migration/validate' -ScriptBlock {
        try {
            $b = ConvertFrom-RequestBody $WebEvent.Request.Body
            Write-PodeJsonResponse -Value (Test-MigrationInput (Get-PodeState -Name Root) ([string]$b.input))
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Get -Path '/api/migration/assessments/:id' -ScriptBlock {
        try {
            Write-PodeJsonResponse -Value (New-MigrationDraftFromAssessment (Get-PodeState -Name Root) $WebEvent.Parameters['id']) -Depth 25
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Post -Path '/api/migration/runs' -ScriptBlock {
        try {
            $b = ConvertFrom-RequestBody $WebEvent.Request.Body
            if ([string]$b.mode -notin @('Preview', 'WhatIf', 'Execute')) { throw [ArgumentException]::new('Choose Preview, WhatIf or Execute.') }
            $id = Start-MigrationRun -Root (Get-PodeState -Name Root) -Json ([string]$b.input) -Mode $b.mode `
                -PreviewId ([string]$b.previewId) `
                -ExpectedHash ([string]$b.expectedHash) -Confirmation ([string]$b.confirmation)
            Write-PodeJsonResponse -Value @{ id = $id }
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Post -Path '/api/migration/rollback' -ScriptBlock {
        try {
            $b = ConvertFrom-RequestBody $WebEvent.Request.Body
            if ([string]$b.mode -notin @('RollbackPreview', 'RollbackExecute')) { throw [ArgumentException]::new('Choose RollbackPreview or RollbackExecute.') }
            $id = Start-RollbackRun -Root (Get-PodeState -Name Root) -SourceRunId ([string]$b.sourceRunId) -Mode $b.mode `
                -PreviewId ([string]$b.previewId) -ExpectedHash ([string]$b.expectedHash) -Confirmation ([string]$b.confirmation)
            Write-PodeJsonResponse -Value @{ id = $id }
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Post -Path '/api/runs' -ScriptBlock {
        try {
            $b = ConvertFrom-RequestBody $WebEvent.Request.Body
            $mode = if ($b.Contains('mode') -and $b.mode) { [string]$b.mode } else { 'Plan' }
            Write-PodeJsonResponse -Value @{ id = (Start-AssessmentRun (Get-PodeState -Name Root) ([string]$b.config) $mode) }
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Post -Path '/api/demo' -ScriptBlock {
        try { Write-PodeJsonResponse -Value @{ id = (New-DemoRun (Get-PodeState -Name Root)) } }
        catch { Write-PodeJsonResponse -StatusCode 500 -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Get -Path '/api/runs/:id' -ScriptBlock {
        try {
            $d = Get-RunDetail (Get-PodeState -Name Root) $WebEvent.Parameters['id']
            if (!$d) { Write-PodeJsonResponse -StatusCode 404 -Value @{ error = 'Run not found' } } else { Write-PodeJsonResponse -Value $d -Depth 20 }
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Get -Path '/api/runs/:id/log' -ScriptBlock {
        try {
            $offset = 0L; [void][long]::TryParse([string]$WebEvent.Query['offset'], [ref]$offset)
            Write-PodeJsonResponse -Value (Get-RunLog (Get-PodeState -Name Root) $WebEvent.Parameters['id'] $offset)
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
    Add-PodeRoute -Method Get -Path '/api/runs/:id/files/:file' -ScriptBlock {
        try {
            $f = Get-RunFile (Get-PodeState -Name Root) $WebEvent.Parameters['id'] $WebEvent.Parameters['file']
            if (!$f) { Write-PodeJsonResponse -StatusCode 404 -Value @{ error = 'File not found' }; return }
            Set-PodeHeader -Name 'Content-Disposition' -Value "attachment; filename=`"$($f.Name)`""
            Write-PodeFileResponse -Path $f.FullName -ContentType 'application/octet-stream'
        }
        catch { Write-PodeJsonResponse -StatusCode $(if ($_.Exception -is [ArgumentException]) { 400 } else { 500 }) -Value @{ error = $_.Exception.Message } }
    }
}
