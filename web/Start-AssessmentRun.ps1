#requires -Version 7.2
# Child-process entry point used by the web UI. Runs the same assessment as Invoke-MigrationAssessment.ps1
# and keeps output/<run>/run-status.json up to date for the dashboard.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ConfigPath,
    [Parameter(Mandatory)][ValidateSet('Assess', 'Plan')][string]$Mode,
    [Parameter(Mandatory)][string]$OutputPath,
    [string]$ConfigName
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$statusPath = Join-Path $OutputPath 'run-status.json'
$started = (Get-Date).ToUniversalTime().ToString('o')

function Write-RunStatus([string]$Status, [string]$ErrorText) {
    [ordered]@{
        RunId = (Split-Path $OutputPath -Leaf); Status = $Status; Mode = $Mode; ConfigName = $ConfigName
        StartedAtUtc = $started; EndedAtUtc = $(if ($Status -ne 'Running') { (Get-Date).ToUniversalTime().ToString('o') } else { $null })
        Pid = $PID; Error = $ErrorText
    } | ConvertTo-Json | Set-Content $statusPath -Encoding utf8
}

Write-RunStatus 'Running'
try {
    Write-Host "Run $(Split-Path $OutputPath -Leaf) started at $started (mode: $Mode, config: $ConfigName)"
    & (Join-Path $root 'Invoke-MigrationAssessment.ps1') -ConfigPath $ConfigPath -Mode $Mode -OutputPath $OutputPath
    Write-RunStatus 'Succeeded'
    Write-Host 'RUN SUCCEEDED'
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    Write-RunStatus 'Failed' $_.Exception.Message
    Write-Host 'RUN FAILED'
    exit 1
}
