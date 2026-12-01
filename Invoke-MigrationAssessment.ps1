#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ConfigPath,
    [ValidateSet('Assess', 'Plan')][string]$Mode = 'Assess',
    # Optional. Defaults to output/<yyyyMMdd-HHmmss>. The web UI passes an explicit folder per run.
    [string]$OutputPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
foreach ($m in 'MigrationToolkit', 'D365Topology', 'TeamsReadiness', 'MigrationPlan', 'AssessmentRunner') {
    Import-Module "$root/src/$m.psm1" -Force -DisableNameChecking
}
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json -AsHashtable
if (!$OutputPath) { $OutputPath = Join-Path $root "output/$(Get-Date -Format 'yyyyMMdd-HHmmss')" }
$null = Invoke-FullAssessment -Config $config -Mode $Mode -OutputPath $OutputPath
