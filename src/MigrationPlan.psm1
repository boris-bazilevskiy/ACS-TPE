Set-StrictMode -Version Latest

function New-MigrationPlan {
    [CmdletBinding()]
    # Reconciliation and DomainReadiness can be passed as objects (preferred). When omitted they are read
    # from the CSVs in OutputPath, which keeps the original file-based behaviour. Files are written only
    # when OutputPath is supplied.
    param([hashtable]$Config, [string]$OutputPath, $D365Topology, $TeamsReadiness, [object[]]$Reconciliation, [object[]]$DomainReadiness)
    $d365Enabled = [bool]$Config.D365.Enabled
    $scenario = if ($d365Enabled) { 'ACS-D365-Teams' } else { 'ACS-Teams-Only' }
    $recon = if ($PSBoundParameters.ContainsKey('Reconciliation')) { @($Reconciliation) } else { @(Import-Csv (Join-Path $OutputPath 'Number-Reconciliation.csv')) }
    $domain = if ($PSBoundParameters.ContainsKey('DomainReadiness')) { @($DomainReadiness) } else { @(Import-Csv (Join-Path $OutputPath 'Domain-And-FQDN-Readiness.csv')) }
    $assign = @{}
    foreach ($a in @($TeamsReadiness.Datasets.PhoneAssignments.Records)) {
        if ($a -and $a.TelephoneNumber) { $assign[('+' + ($a.TelephoneNumber -replace '[^0-9]', ''))] = $a }
    }
    $waves = @()
    $i = 0
    foreach ($n in $recon) {
        $i++
        $a = $assign[$n.PhoneNumber]
        $block = @()
        if ($n.BlockingIssue) { $block += $n.BlockingIssue }
        if ($n.TargetModel -eq 'Teams Direct Routing' -and @($domain | Where-Object DomainStatus -NE 'VerifiedExactDomain').Count) { $block += 'M365 domain not verified' }
        if ($a -and $a.AssignedPstnTargetId) { $block += 'Number already assigned in Teams' }
        if (!$TeamsReadiness.RALicenseCapacity.SkuPresent) { $block += 'Teams Phone Resource Account SKU missing' }
        $waves += [pscustomobject][ordered]@{
            Wave                     = if ($i -eq 1) { 'Pilot' } else { 'Wave-1' }
            PhoneNumber              = $n.PhoneNumber
            SourceModel              = $n.SourceModel
            TargetModel              = $n.TargetModel
            D365Enabled              = $d365Enabled
            D365Status               = if ($d365Enabled) { $n.D365Status } else { 'NotApplicable' }
            D365RecordId             = if ($d365Enabled) { $n.D365RecordId } else { $null }
            D365Environment          = if ($d365Enabled) { $Config.D365.EnvironmentUrl } else { $null }
            TargetResourceAccountUPN = "ra_$($n.PhoneNumber -replace '[^0-9]', '')@$($Config.Migration.ResourceAccountDomain)"
            ExistingTeamsAssignment  = if ($a) { $a.AssignedPstnTargetId } else { '' }
            ApprovalStatus           = 'Pending'
            CutoverStrategy          = if ($n.SourceModel -eq 'ACS Direct Routing') { 'SafeParallelAlias' } else { 'Support-assisted number move' }
            RequestedCutoverUtc      = ''
            ValidationTests          = if ($d365Enabled) { 'Inbound;Outbound;IVR;Queue;Transfer;Recording;Emergency;D365Workstream' } else { 'Inbound;Outbound;IVR;Transfer;Recording;Emergency' }
            RollbackCheckpoint       = 'ACS retained until production validation'
            CleanupAfterDays         = $Config.Migration.CleanupAfterDays
            Blockers                 = ($block -join '; ')
            Ready                    = ($block.Count -eq 0)
        }
    }
    if ($OutputPath) { $waves | Export-Csv (Join-Path $OutputPath 'Migration-Plan.csv') -NoTypeInformation -Encoding utf8BOM }
    $d365Complete = if (!$d365Enabled) { $null } else { @($D365Topology.Status | Where-Object Succeeded -EQ $false).Count -eq 0 }
    $plan = [ordered]@{
        SchemaVersion    = '1.1'
        PlanId           = [guid]::NewGuid().Guid
        GeneratedAtUtc   = (Get-Date).ToUniversalTime().ToString('o')
        TenantId         = $Config.TenantId
        Scenario         = $scenario
        D365Enabled      = $d365Enabled
        ExecutionAllowed = $false
        ApprovalRequired = $true
        Waves            = $waves
        GlobalGates      = [ordered]@{
            D365TopologyStatus     = if ($d365Enabled) { $(if ($d365Complete) { 'Complete' } else { 'Incomplete' }) } else { 'NotApplicable' }
            D365TopologyComplete   = $d365Complete
            TeamsReadinessComplete = (@($TeamsReadiness.Status | Where-Object Succeeded -EQ $false).Count -eq 0)
            RALicenseCapacity      = $TeamsReadiness.RALicenseCapacity.Available
            DomainReadiness        = (@($domain | Where-Object DomainStatus -NE 'VerifiedExactDomain').Count -eq 0)
        }
    }
    if ($OutputPath) { $plan | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $OutputPath 'Migration-Plan.json') -Encoding utf8 }
    return [pscustomobject]$plan
}

Export-ModuleMember -Function New-MigrationPlan
