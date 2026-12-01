#requires -Version 7.2
# Child-process entry point used by the web UI. Runs Invoke-MigrationAssessment.ps1, which keeps
# output/<run>/run-status.json up to date, and adds clear start/end lines to the run log.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ConfigPath,
    [Parameter(Mandatory)][ValidateSet('Assess', 'Plan', 'Licensing')][string]$Mode,
    [Parameter(Mandatory)][string]$OutputPath,
    [string]$ConfigName
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
try {
    Write-Host "Run $(Split-Path $OutputPath -Leaf) started (mode: $Mode, config: $ConfigName)"
    & (Join-Path $root 'Invoke-MigrationAssessment.ps1') -ConfigPath $ConfigPath -Mode $Mode -OutputPath $OutputPath -ConfigName $ConfigName
    Write-Host 'RUN SUCCEEDED'
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)"
    Write-Host 'RUN FAILED'
    exit 1
}
