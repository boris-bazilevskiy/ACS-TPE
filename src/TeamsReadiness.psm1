Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-ReadSafe([string]$Name, [scriptblock]$Script) {
    try {
        [pscustomobject]@{ Name = $Name; Succeeded = $true; Records = @(& $Script); Error = $null }
    }
    catch {
        [pscustomobject]@{ Name = $Name; Succeeded = $false; Records = @(); Error = $_.Exception.Message }
    }
}

function Get-TeamsReadiness {
    [CmdletBinding()]
    param([hashtable]$Config, [string]$OutputPath)
    Write-Host 'Collecting Teams readiness (Resource Accounts, numbers, gateways, routes, policies, emergency locations, licenses)...'
    Import-Module MicrosoftTeams
    Import-Module Microsoft.Graph.Users
    Import-Module Microsoft.Graph.Identity.DirectoryManagement
    $r = @{}
    $r.ResourceAccounts = Invoke-ReadSafe 'ResourceAccounts' { Get-CsOnlineApplicationInstance }
    $r.PhoneAssignments = Invoke-ReadSafe 'PhoneAssignments' { Get-CsPhoneNumberAssignment -Top 10000 }
    $r.Gateways = Invoke-ReadSafe 'Gateways' { Get-CsOnlinePSTNGateway }
    $r.VoiceRoutes = Invoke-ReadSafe 'VoiceRoutes' { Get-CsOnlineVoiceRoute }
    $r.VoiceRoutingPolicies = Invoke-ReadSafe 'VoiceRoutingPolicies' { Get-CsOnlineVoiceRoutingPolicy }
    $r.EmergencyLocations = Invoke-ReadSafe 'EmergencyLocations' { Get-CsOnlineLisLocation }
    $r.Skus = Invoke-ReadSafe 'SubscribedSkus' { Get-MgSubscribedSku -All }
    New-TeamsReadinessResult -Datasets $r -OutputPath $OutputPath
}

function Get-RALicenseCapacity {
    param([object[]]$Skus)
    $raSku = @($Skus) | Where-Object { $_ -and $_.SkuPartNumber -eq 'PHONESYSTEM_VIRTUALUSER' } | Select-Object -First 1
    [pscustomobject]@{
        SkuPresent = [bool]$raSku
        Enabled    = if ($raSku) { $raSku.PrepaidUnits.Enabled } else { 0 }
        Consumed   = if ($raSku) { $raSku.ConsumedUnits } else { 0 }
        Available  = if ($raSku) { $raSku.PrepaidUnits.Enabled - $raSku.ConsumedUnits } else { 0 }
    }
}

function New-TeamsReadinessResult {
    # Pure apart from optional export: builds status and license capacity from collected datasets.
    param([hashtable]$Datasets, [string]$OutputPath)
    $license = Get-RALicenseCapacity $Datasets.Skus.Records
    $status = foreach ($k in ($Datasets.Keys | Sort-Object)) {
        [pscustomobject]@{ Dataset = $k; Status = $(if ($Datasets[$k].Succeeded) { 'Succeeded' } else { 'Failed' }); Succeeded = $Datasets[$k].Succeeded; RecordCount = @($Datasets[$k].Records).Count; Error = $Datasets[$k].Error }
    }
    if ($OutputPath) {
        foreach ($k in $Datasets.Keys) {
            ConvertTo-Json -InputObject @($Datasets[$k].Records) -Depth 20 | Set-Content (Join-Path $OutputPath "Teams-$k.json") -Encoding utf8
        }
        $status | Export-Csv (Join-Path $OutputPath 'Teams-Readiness-Status.csv') -NoTypeInformation -Encoding utf8BOM
        $license | ConvertTo-Json | Set-Content (Join-Path $OutputPath 'Teams-RA-License-Capacity.json') -Encoding utf8
    }
    [pscustomobject]@{ Datasets = $Datasets; RALicenseCapacity = $license; Status = @($status) }
}

Export-ModuleMember -Function Get-TeamsReadiness, New-TeamsReadinessResult, Get-RALicenseCapacity
