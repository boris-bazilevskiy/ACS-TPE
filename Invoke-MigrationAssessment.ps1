#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ConfigPath,
    [ValidateSet('Assess', 'Plan', 'Licensing')][string]$Mode = 'Assess',
    # Optional. Defaults to output/<yyyyMMdd-HHmmss>. The web UI passes an explicit folder per run.
    [string]$OutputPath,
    # Optional label recorded in run-status.json (the web UI passes the config file name).
    [string]$ConfigName
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
if (!$OutputPath) { $OutputPath = Join-Path $root "output/$(Get-Date -Format 'yyyyMMdd-HHmmss')" }
if (!$ConfigName) { $ConfigName = Split-Path $ConfigPath -Leaf }
New-Item -ItemType Directory -Force $OutputPath | Out-Null

# run-status.json records whether the run finished. Evidence files are written part-way through, so their
# presence alone does not prove success; the dashboard reads this file instead.
$statusPath = Join-Path $OutputPath 'run-status.json'
$started = (Get-Date).ToUniversalTime().ToString('o')
if (Test-Path $statusPath) {
    # Keep the start time the web UI recorded when it reserved this run.
    try { $prev = Get-Content $statusPath -Raw | ConvertFrom-Json; if ($prev.StartedAtUtc) { $started = ([datetime]$prev.StartedAtUtc).ToUniversalTime().ToString('o') } } catch { }
}
function Write-RunStatus([string]$Status, [string]$ErrorText) {
    [ordered]@{
        RunId        = (Split-Path $OutputPath -Leaf)
        Status       = $Status
        Mode         = $Mode
        ConfigName   = $ConfigName
        StartedAtUtc = $started
        EndedAtUtc   = $(if ($Status -ne 'Running') { (Get-Date).ToUniversalTime().ToString('o') } else { $null })
        Pid          = $PID
        Error        = $ErrorText
    } | ConvertTo-Json | Set-Content $statusPath -Encoding utf8
}

Write-RunStatus 'Running'
try {
    foreach ($m in 'MigrationToolkit', 'D365Topology', 'TeamsReadiness', 'MigrationPlan', 'LicenseReadiness', 'AssessmentRunner') {
        Import-Module "$root/src/$m.psm1" -Force -DisableNameChecking
    }
    $config = Get-Content $ConfigPath -Raw | ConvertFrom-Json -AsHashtable
    $null = Invoke-FullAssessment -Config $config -Mode $Mode -OutputPath $OutputPath
    Write-RunStatus 'Succeeded'
}
catch {
    Write-RunStatus 'Failed' $_.Exception.Message
    throw
}
