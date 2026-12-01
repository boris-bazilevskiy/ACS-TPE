#requires -Version 7.2
<#
.SYNOPSIS
  Generates a demo assessment run from synthetic data, with no tenant sign-in and no network calls.
.DESCRIPTION
  Feeds fictitious Contoso inventories through the real toolkit functions (reconciliation, domain
  readiness, Teams readiness, migration plan) and writes the same evidence files as a real run.
  Use it to explore the web UI, train operators or test changes. Every number is in the 555 range.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
foreach ($m in 'MigrationToolkit', 'TeamsReadiness', 'MigrationPlan', 'LicenseReadiness', 'AssessmentRunner') { Import-Module "$root/src/$m.psm1" -Force -DisableNameChecking }

$config = Get-Content "$root/config/config.sample.json" -Raw | ConvertFrom-Json -AsHashtable
$config.Assessment.CustomerName = 'Contoso (demo data)'
$config.Licensing.AdditionalPhoneUsers = 2
New-Item -ItemType Directory -Force $OutputPath | Out-Null

# --- Synthetic source inventories -------------------------------------------------------------
$acs = [pscustomobject]@{
    Endpoint         = 'https://contoso-acs.communication.azure.com'
    PurchasedNumbers = @(100..104 | ForEach-Object { [pscustomobject]@{ phoneNumber = "+1206555$('{0:D4}' -f $_)"; phoneNumberType = 'geographic' } })
    Sip              = [pscustomobject]@{
        trunks = [pscustomobject]@{
            'sbc1.contoso.com'        = [pscustomobject]@{ sipSignalingPort = 5061 }
            'sbc2.fabrikam-voice.net' = [pscustomobject]@{ sipSignalingPort = 5061 }
        }
        routes = @([pscustomobject]@{ name = 'DR-Redmond'; numberPattern = '^\+1425555\d{4}$'; trunks = @('sbc1.contoso.com', 'sbc2.fabrikam-voice.net') })
    }
    SipError         = $null
}
$d365 = @(
    100..103 | ForEach-Object { [pscustomobject]@{ msdyn_phonenumber = "+1206555$('{0:D4}' -f $_)"; msdyn_ocphonenumberid = [guid]::NewGuid().Guid } }
    [pscustomobject]@{ msdyn_phonenumber = '+1 (425) 555-0110'; msdyn_ocphonenumberid = [guid]::NewGuid().Guid }
    [pscustomobject]@{ msdyn_phonenumber = '+14255550111'; msdyn_ocphonenumberid = [guid]::NewGuid().Guid }
    [pscustomobject]@{ msdyn_phonenumber = '+18005550199'; msdyn_ocphonenumberid = [guid]::NewGuid().Guid }
)
$m365Domains = @(
    [pscustomobject]@{ Id = 'contoso.com'; IsVerified = $true }
    [pscustomobject]@{ Id = 'fabrikam-voice.net'; IsVerified = $false }
)
$teamsGateways = @([pscustomobject]@{ Identity = 'sbc1.contoso.com' })

# --- Real toolkit logic -------------------------------------------------------------------------
Write-Host 'Demo: reconciling synthetic ACS and D365 inventories...'
$trunks = @(Get-SipTrunks $acs)
$domains = @(Get-M365Readiness -Trunks $trunks -Domains $m365Domains -Gateways $teamsGateways)
$assessment = New-AssessmentResult -Config $config -Mode 'Plan' -ACSInventory $acs -D365Records $d365 -Trunks $trunks -DomainReadiness $domains
Export-ACSAssessment $assessment $OutputPath

$d365Status = @(
    foreach ($n in @(@('PhoneNumbers', 7), @('PhoneNumberRoutes', 2), @('Workstreams', 3), @('Queues', 4), @('ProviderSettings', 1), @('ProviderSettingEntries', 6), @('ResourceAccountUsers', 2))) {
        [pscustomobject]@{ Dataset = $n[0]; Status = 'Succeeded'; Succeeded = $true; RecordCount = $n[1]; Error = $null }
    }
)
$d365Status | Export-Csv (Join-Path $OutputPath 'D365-Topology-Status.csv') -NoTypeInformation -Encoding utf8BOM
$d365Topology = [pscustomobject]@{ Enabled = $true; Status = $d365Status; Datasets = @{} }

# --- Synthetic licensing data ------------------------------------------------------------------------
$plan = @{ Teams = [guid]::NewGuid().Guid; Phone = [guid]::NewGuid().Guid; Exchange = [guid]::NewGuid().Guid; RA = [guid]::NewGuid().Guid }
$e5Id = [guid]::NewGuid().Guid; $raSkuId = [guid]::NewGuid().Guid
$sp = { param($name, $id) [pscustomobject]@{ ServicePlanName = $name; ServicePlanId = $id } }
$demoSkus = @(
    [pscustomobject]@{ SkuPartNumber = 'SPE_E5'; SkuId = $e5Id; CapabilityStatus = 'Enabled'; ConsumedUnits = 46; PrepaidUnits = [pscustomobject]@{ Enabled = 50 }
        ServicePlans = @((& $sp 'TEAMS1' $plan.Teams), (& $sp 'MCOEV' $plan.Phone), (& $sp 'EXCHANGE_S_ENTERPRISE' $plan.Exchange)) }
    [pscustomobject]@{ SkuPartNumber = 'PHONESYSTEM_VIRTUALUSER'; SkuId = $raSkuId; CapabilityStatus = 'Enabled'; ConsumedUnits = 3; PrepaidUnits = [pscustomobject]@{ Enabled = 7 }
        ServicePlans = @((& $sp 'MCOEV_VIRTUALUSER' $plan.RA)) }
)
$raMainId = [guid]::NewGuid().Guid; $raLegacyId = [guid]::NewGuid().Guid
$lic = { param($skuId, $disabled) [pscustomobject]@{ SkuId = $skuId; DisabledPlans = @($disabled) } }
$demoUsers = @(
    1..5 | ForEach-Object { [pscustomobject]@{ Id = [guid]::NewGuid().Guid; AccountEnabled = $true; AssignedLicenses = @(& $lic $e5Id @()) } }
    # Phone System with the Teams plan disabled -> "Manual validation required" finding
    [pscustomobject]@{ Id = [guid]::NewGuid().Guid; AccountEnabled = $true; AssignedLicenses = @(& $lic $e5Id @($plan.Teams)) }
    [pscustomobject]@{ Id = $raMainId; AccountEnabled = $false; AssignedLicenses = @(& $lic $raSkuId @()) }
    # Existing resource account without a resource license and with sign-in enabled
    [pscustomobject]@{ Id = $raLegacyId; AccountEnabled = $true; AssignedLicenses = @() }
)

$ok = { param($records) [pscustomobject]@{ Succeeded = $true; Records = @($records); Error = $null } }
$teamsDatasets = @{
    ResourceAccounts     = & $ok @(
        [pscustomobject]@{ UserPrincipalName = 'cc-ra-main@contoso.com'; ObjectId = $raMainId; ApplicationId = '33333333-3333-3333-3333-333333333333' }
        [pscustomobject]@{ UserPrincipalName = 'cc-ra-legacy@contoso.com'; ObjectId = $raLegacyId; ApplicationId = '33333333-3333-3333-3333-333333333333' }
    )
    PhoneAssignments     = & $ok @([pscustomobject]@{ TelephoneNumber = '+12065550102'; AssignedPstnTargetId = [guid]::NewGuid().Guid; NumberType = 'CallingPlan' })
    Gateways             = & $ok $teamsGateways
    VoiceRoutes          = & $ok @([pscustomobject]@{ Identity = 'Redmond-Route'; NumberPattern = '^\+1425555\d{4}$' })
    VoiceRoutingPolicies = & $ok @([pscustomobject]@{ Identity = 'Tag:Redmond-PSTN' })
    EmergencyLocations   = [pscustomobject]@{ Succeeded = $false; Records = @(); Error = 'Demo: Get-CsOnlineLisLocation returned 403 Forbidden (Teams Communications Administrator role required).' }
    Skus                 = & $ok $demoSkus
}
$teams = New-TeamsReadinessResult -Datasets $teamsDatasets -OutputPath $OutputPath

Write-Host 'Demo: license readiness...'
$inv = Get-LicenseInventory -Skus $demoSkus -Users $demoUsers -ResourceAccounts @($teamsDatasets.ResourceAccounts.Records)
$planned = @($assessment.Reconciliation | ForEach-Object { Get-TargetResourceAccountUpn $_.PhoneNumber $config })
$license = New-LicenseReadinessResult -Inventory $inv -AdditionalPhoneUsers $config.Licensing.AdditionalPhoneUsers -PlannedResourceAccountUpns $planned -TenantId $config.TenantId
Export-LicenseReadiness $license $OutputPath

$plan = New-MigrationPlan -Config $config -OutputPath $OutputPath -D365Topology $d365Topology -TeamsReadiness $teams `
    -Reconciliation $assessment.Reconciliation -DomainReadiness $assessment.DomainReadiness -LicenseReadiness $license
$report = New-ReadinessReport -Config $config -Mode 'Plan' -Assessment $assessment -D365Topology $d365Topology -TeamsReadiness $teams -License $license -Plan $plan
Export-ReadinessReport $report $OutputPath

$log = @(
    'Demo run generated from synthetic data. No tenant was contacted.'
    "Numbers: $(@($assessment.Reconciliation).Count)  Blockers: $($assessment.Summary.Blockers)"
    "Licensing verdict: $($license.Summary.OverallVerdict)"
    "Overall readiness: $($report.OverallVerdict)"
    'RUN SUCCEEDED'
)
Set-Content (Join-Path $OutputPath 'run.log') $log -Encoding utf8
[ordered]@{ RunId = (Split-Path $OutputPath -Leaf); Status = 'Succeeded'; Demo = $true; Mode = 'Plan'; ConfigName = 'demo data'; StartedAtUtc = (Get-Date).ToUniversalTime().ToString('o'); EndedAtUtc = (Get-Date).ToUniversalTime().ToString('o') } |
    ConvertTo-Json | Set-Content (Join-Path $OutputPath 'run-status.json') -Encoding utf8
Write-Host "Demo assessment written to $OutputPath"
