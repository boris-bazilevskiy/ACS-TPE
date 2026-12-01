#requires -Version 7.2
<#
.SYNOPSIS
  Licensing-only, read-only Teams Phone / resource account readiness assessment.
.DESCRIPTION
  Runs the toolkit's LicenseReadiness module on its own: subscribed SKUs, user Phone System / Teams
  entitlements (in memory only) and, optionally, Teams resource accounts. It needs no ACS details.

  Use either an existing assessment config (-ConfigPath), which supplies the tenant, sign-in method and
  the Licensing section, or -TenantId on its own. Command-line values override the config.
  This replaces the standalone TPE-License-Readiness.ps1 v0.2 and keeps its parameters.

  Writes to the output folder:
    License-SKU-Inventory.csv, License-Readiness-Findings.csv, License-Readiness-Summary.csv/.json,
    Readiness-Report.json/.md and run-status.json
  It never purchases, assigns, removes or changes licenses.
.EXAMPLE
  ./Invoke-LicenseReadiness.ps1 -TenantId <tenant-guid> -AdditionalPhoneUsers 150 -AdditionalResourceAccounts 20
.EXAMPLE
  ./Invoke-LicenseReadiness.ps1 -ConfigPath ./config/contoso.json -SkipTeamsScan
.EXAMPLE
  ./Invoke-LicenseReadiness.ps1 -TenantId <tenant-guid> -SkipUserScan -SkipTeamsScan   # SKU inventory only
#>
[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$TenantId,
    [ValidateRange(0, 10000000)][Nullable[int]]$AdditionalPhoneUsers,
    [ValidateRange(0, 10000000)][Nullable[int]]$AdditionalResourceAccounts,
    [string]$OutputDirectory,
    [switch]$SkipTeamsScan,
    [switch]$SkipUserScan,
    [ValidateSet('Interactive', 'DeviceCode')][string]$AuthMethod
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path

if ($ConfigPath) { $config = Get-Content $ConfigPath -Raw | ConvertFrom-Json -AsHashtable }
else {
    # Minimal read-only config: only what licensing needs.
    $config = [ordered]@{
        Assessment = [ordered]@{ ReadOnly = $true }
        Migration  = [ordered]@{ AllowExecution = $false }
        Porting    = [ordered]@{ ReleaseFromACSBeforeMove = $false }
        Teams      = [ordered]@{ Enabled = $true }
    }
}
if ($TenantId) { $config.TenantId = $TenantId }
if (!$config.Contains('TenantId') -or !$config.TenantId) { throw 'Specify -TenantId or a -ConfigPath that contains TenantId.' }
if (!$config.Contains('Licensing') -or !$config.Licensing) { $config.Licensing = [ordered]@{} }
if ($null -ne $AdditionalPhoneUsers) { $config.Licensing.AdditionalPhoneUsers = $AdditionalPhoneUsers }
if ($null -ne $AdditionalResourceAccounts) { $config.Licensing.AdditionalResourceAccounts = $AdditionalResourceAccounts }
if ($SkipUserScan) { $config.Licensing.ScanUsers = $false }
if ($SkipTeamsScan) { $config.Licensing.ScanResourceAccounts = $false }
if ($AuthMethod) { $config.Auth = [ordered]@{ Method = $AuthMethod } }

if (!$OutputDirectory) { $OutputDirectory = Join-Path $root "output/licensing-$(Get-Date -Format 'yyyyMMdd-HHmmss')" }
$tmp = Join-Path ([IO.Path]::GetTempPath()) "acs-tpe-licensing-$([guid]::NewGuid().Guid).json"
try {
    # Keeps only what licensing needs (no ACS key) and creates the file readable by the current user only.
    Import-Module (Join-Path $root 'src/LicenseReadiness.psm1') -DisableNameChecking
    Write-LicensingConfigFile -Config $config -Path $tmp
    $name = if ($ConfigPath) { Split-Path $ConfigPath -Leaf } else { 'licensing (command line)' }
    & (Join-Path $root 'Invoke-MigrationAssessment.ps1') -ConfigPath $tmp -Mode Licensing -OutputPath $OutputDirectory -ConfigName $name
}
finally { Remove-Item $tmp -ErrorAction SilentlyContinue }
