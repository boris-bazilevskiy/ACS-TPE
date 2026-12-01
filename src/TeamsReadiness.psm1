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
    $raSku = $r.Skus.Records | Where-Object SkuPartNumber -EQ 'PHONESYSTEM_VIRTUALUSER' | Select-Object -First 1
    $license = [pscustomobject]@{
        SkuPresent = [bool]$raSku
        Enabled    = if ($raSku) { $raSku.PrepaidUnits.Enabled } else { 0 }
        Consumed   = if ($raSku) { $raSku.ConsumedUnits } else { 0 }
        Available  = if ($raSku) { $raSku.PrepaidUnits.Enabled - $raSku.ConsumedUnits } else { 0 }
    }
    foreach ($k in $r.Keys) {
        $r[$k].Records | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $OutputPath "Teams-$k.json") -Encoding utf8
    }
    $status = foreach ($k in $r.Keys) {
        [pscustomobject]@{ Dataset = $k; Succeeded = $r[$k].Succeeded; RecordCount = $r[$k].Records.Count; Error = $r[$k].Error }
    }
    $status | Export-Csv (Join-Path $OutputPath 'Teams-Readiness-Status.csv') -NoTypeInformation -Encoding utf8BOM
    $license | ConvertTo-Json | Set-Content (Join-Path $OutputPath 'Teams-RA-License-Capacity.json') -Encoding utf8
    [pscustomobject]@{ Datasets = $r; RALicenseCapacity = $license; Status = $status }
}

Export-ModuleMember -Function Get-TeamsReadiness
