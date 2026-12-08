#requires -Version 7.2
<#
.SYNOPSIS
  Previews or explicitly executes state-aware recovery from a provisioning change journal.
#>
[CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='High')]
param(
    [Parameter(Mandatory)][string]$JournalPath,
    [Parameter(Mandatory)][string]$OutputPath,
    [string]$PreviewPath,
    [string]$ExpectedPreviewHash,
    [switch]$Execute
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'src\TpeRollback.psm1') -Force
$JournalPath = (Resolve-Path $JournalPath).Path
$lock = [IO.File]::Open("$JournalPath.lock", 'OpenOrCreate', 'ReadWrite', 'None')
$sourceLock = $null
$previewLock = $null
try {
    $sourceLock = [IO.File]::Open($JournalPath, 'Open', 'Read', 'Read')
    $source = Read-TpeJournal $JournalPath
    $preview = $null
    if ($Execute) {
        if (!$PreviewPath) { throw 'Execute requires a saved rollback PreviewPath. Preview the current live state first.' }
        if (!$ExpectedPreviewHash) { throw 'Execute requires the approved ExpectedPreviewHash.' }
        $previewLock = [IO.File]::Open((Resolve-Path $PreviewPath).Path, 'Open', 'Read', 'Read')
        if ((Get-FileHash $PreviewPath -Algorithm SHA256).Hash -ne $ExpectedPreviewHash) { throw 'Rollback preview hash changed.' }
        $preview = Get-Content $PreviewPath -Raw | ConvertFrom-Json -AsHashtable
        if ($preview.SourceJournalSha256 -ne (Get-FileHash $JournalPath -Algorithm SHA256).Hash -or $preview.TenantId -ne $source.TenantId) {
            throw 'Rollback preview does not match the source journal and tenant.'
        }
    }
    if (!(Test-Path $OutputPath -PathType Container)) { $null = New-Item $OutputPath -ItemType Directory -ErrorAction Stop }
    $evidenceName = if ($Execute) { 'Rollback-Result.json' } else { 'Rollback-Preview.json' }
    if (Test-Path (Join-Path $OutputPath $evidenceName)) { throw 'Rollback evidence already exists in this output folder. Use a new folder for each preview/attempt.' }
    Import-Module MicrosoftTeams -ErrorAction Stop
    Connect-MicrosoftTeams -TenantId $source.TenantId -ErrorAction Stop | Out-Null
    if ($Execute) {
        $confirmation = @{}
        if ($PSBoundParameters.ContainsKey('Confirm')) { $confirmation.Confirm = [bool]$PSBoundParameters.Confirm }
        Invoke-TpeRollback -JournalPath $JournalPath -Preview $preview -ResultPath (Join-Path $OutputPath 'Rollback-Result.json') -WhatIf:$WhatIfPreference @confirmation
    }
    else {
        $plan = Get-TpeRollbackPlan $JournalPath
        Write-TpeDurableJson (Join-Path $OutputPath 'Rollback-Preview.json') $plan
        Write-Host "Rollback preview saved. Tenant: $($source.TenantId). No tenant changes were made."
        $plan
    }
}
finally { if ($previewLock) { $previewLock.Dispose() }; if ($sourceLock) { $sourceLock.Dispose() }; $lock.Dispose() }
