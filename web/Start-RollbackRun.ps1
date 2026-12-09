#requires -Version 7.2
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputPath)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$statusPath = Join-Path $OutputPath 'run-status.json'
$status = Get-Content $statusPath -Raw | ConvertFrom-Json -AsHashtable
try {
    $status.Pid = $PID
    $status | ConvertTo-Json | Set-Content $statusPath -Encoding utf8
    Import-Module (Join-Path $root 'web\WebUI.psm1') -Force
    $sourcePath = Get-ToolkitPath $root output $status.SourceRunId
    $journalPath = Join-Path $sourcePath 'Teams-TPE-Change-Journal.json'
    if ((Get-FileHash $journalPath -Algorithm SHA256).Hash -ne $status.SourceJournalSha256) {
        throw 'Source change journal changed before rollback started.'
    }
    $params = @{ JournalPath = $journalPath; OutputPath = $OutputPath }
    if ($status.Mode -eq 'RollbackExecute') {
        $params.Execute = $true; $params.Confirm = $false
        $params.PreviewPath = Join-Path $OutputPath 'rollback-preview-approved.json'
        $params.ExpectedPreviewHash = $status.PreviewSha256
    }
    elseif ($status.Mode -ne 'RollbackPreview') { throw 'Unsupported rollback run mode.' }
    Write-Host "$($status.Mode) started for $($status.SourceRunId). Sign in to the recorded tenant when prompted."
    $result = & (Join-Path $root 'Invoke-TeamsTpeRollback.ps1') @params
    $status.Status = if ($status.Mode -eq 'RollbackExecute') { $result.Status } else { 'Succeeded' }
    Write-Host "Rollback run finished: $($status.Status). Review every manual, conflict and failed step."
}
catch {
    $status.Status = 'Failed'; $status.Error = $_.Exception.Message
    Write-Host "ROLLBACK RUN FAILED: $($_.Exception.Message). Preserve both journals and preview live state again before retrying."
}
finally {
    $status.CompletedAtUtc = [datetime]::UtcNow.ToString('o')
    $status | ConvertTo-Json | Set-Content $statusPath -Encoding utf8
}
if ($status.Status -eq 'Failed') { exit 1 }
