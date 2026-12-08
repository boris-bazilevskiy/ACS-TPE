#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputPath,
    [Parameter(Mandatory)][ValidateSet('Preview', 'WhatIf', 'Execute')][string]$Mode
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$statusPath = Join-Path $OutputPath 'run-status.json'
$status = Get-Content $statusPath -Raw | ConvertFrom-Json -AsHashtable
try {
    $status.Pid = $PID
    $status | ConvertTo-Json | Set-Content $statusPath -Encoding utf8
    $inputPath = Join-Path $OutputPath 'tpe-provisioning-input.json'
    if ((Get-FileHash $inputPath -Algorithm SHA256).Hash -ne $status.InputSha256) {
        throw 'Provisioning input hash changed before the run started.'
    }
    Write-Host "Migration $($status.RunId) started ($Mode). Sign in to the approved tenant when prompted."
    $spec = Get-Content $inputPath -Raw | ConvertFrom-Json -AsHashtable
    if ($spec.eventGrid.deliveryMode -eq 'EventGrid') {
        Import-Module Az.Accounts -ErrorAction Stop
        $azure = @{ Tenant = $spec.tenantId }
        if ($spec.acs.subscriptionId) { $azure.Subscription = $spec.acs.subscriptionId }
        Connect-AzAccount @azure -ErrorAction Stop | Out-Null
        $context = Get-AzContext -ErrorAction Stop
        if (!$context -or [string]$context.Tenant.Id -ne $spec.tenantId) { throw 'Azure sign-in tenant does not match the approved input.' }
    }
    $params = @{ InputPath = $inputPath }
    if ($Mode -eq 'Execute') { $params.Execute = $true; $params.Confirm = $false }
    if ($Mode -eq 'WhatIf') { $params.Execute = $true; $params.WhatIf = $true }
    & (Join-Path $root 'Invoke-TeamsTpeProvisioning.ps1') @params
    $status.Status = 'Succeeded'
    Write-Host 'RUN SUCCEEDED. Review the audit and complete the separate validation gates.'
}
catch {
    $status.Status = 'Failed'
    $status.Error = $_.Exception.Message
    Write-Host "RUN FAILED: $($_.Exception.Message). Changes may already have occurred; inspect live state before retrying."
}
finally {
    $status.CompletedAtUtc = [datetime]::UtcNow.ToString('o')
    $status | ConvertTo-Json | Set-Content $statusPath -Encoding utf8
}
if ($status.Status -eq 'Failed') { exit 1 }
