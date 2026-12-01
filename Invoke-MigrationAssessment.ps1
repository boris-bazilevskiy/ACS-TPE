#requires -Version 7.2
[CmdletBinding()]param([Parameter(Mandatory)][string]$ConfigPath,[ValidateSet('Assess','Plan')][string]$Mode='Assess')
Set-StrictMode -Version Latest;$ErrorActionPreference='Stop';$root=Split-Path -Parent $MyInvocation.MyCommand.Path
Import-Module "$root/src/MigrationToolkit.psm1" -Force;Import-Module "$root/src/D365Topology.psm1" -Force;Import-Module "$root/src/TeamsReadiness.psm1" -Force;Import-Module "$root/src/MigrationPlan.psm1" -Force
$config=Get-Content $ConfigPath -Raw|ConvertFrom-Json -AsHashtable
Invoke-ACSContactCenterAssessment -Config $config -Mode $Mode -RootPath $root
$out=(Get-ChildItem "$root/output" -Directory|Sort-Object Name -Descending|Select-Object -First 1).FullName
$d365=Get-D365Topology -Config $config -OutputPath $out
$teams=Get-TeamsReadiness -Config $config -OutputPath $out
$plan=New-MigrationPlan -Config $config -OutputPath $out -D365Topology $d365 -TeamsReadiness $teams
Write-Host "Extended assessment and migration plan complete: $out"
