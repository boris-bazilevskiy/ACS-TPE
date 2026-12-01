Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Orchestrates the read-only assessment. Used by Invoke-MigrationAssessment.ps1 (CLI),
# Invoke-LicenseReadiness.ps1 (licensing only) and the local web UI runner, so all of them produce the
# same evidence in the same output folder layout.
#
# Modes:
#   Assess    ACS, domains, D365, Teams readiness and license readiness
#   Plan      Assess + migration plan (with per-row resource account license checks)
#   Licensing license readiness only (no ACS, D365 or migration plan)
# Every mode ends with the consolidated Readiness-Report.json / .md.

$script:SafetyFlags = @(
    @{ Section = 'Assessment'; Key = 'ReadOnly'; Expected = $true }
    @{ Section = 'Migration'; Key = 'AllowExecution'; Expected = $false }
    @{ Section = 'Porting'; Key = 'ReleaseFromACSBeforeMove'; Expected = $false }
)

function Get-CfgValue($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { if ($Object.Contains($Name)) { return $Object[$Name] } else { return $null } }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { $p.Value } else { $null }
}

function Test-AssessmentConfigSafety {
    # Returns a list of problems with the read-only safety flags and required values. An empty list means the
    # config is safe to run in that mode. Licensing-only runs do not need ACS details.
    param([hashtable]$Config, [ValidateSet('Assess', 'Plan', 'Licensing')][string]$Mode = 'Plan')
    $problems = @()
    foreach ($f in $script:SafetyFlags) {
        $section = if ($Config.ContainsKey($f.Section)) { $Config[$f.Section] } else { $null }
        $value = if ($section -is [System.Collections.IDictionary] -and $section.Contains($f.Key)) { $section[$f.Key] } else { $null }
        if ($null -eq $value -or [bool]$value -ne $f.Expected) {
            $problems += "$($f.Section).$($f.Key) must be $($f.Expected.ToString().ToLowerInvariant()) (found: $(if ($null -eq $value) { 'missing' } else { $value }))."
        }
    }
    foreach ($k in @('TenantId')) { if (!$Config.ContainsKey($k) -or [string]::IsNullOrWhiteSpace([string]$Config[$k])) { $problems += "$k is required." } }
    if ($Mode -ne 'Licensing') {
        if (!$Config.ContainsKey('ACS') -or !$Config.ACS -or [string]::IsNullOrWhiteSpace([string]$Config.ACS.ConnectionString)) { $problems += 'ACS.ConnectionString is required.' }
        elseif ($Config.ACS.ConnectionString -match '(?i)accesskey\s*=\s*REPLACE_ME') { $problems += 'ACS.ConnectionString still contains the REPLACE_ME placeholder.' }
    }
    $problems
}

function Invoke-LicenseStep {
    # Runs license readiness inside a full assessment, reusing the SKUs and Teams resource accounts the
    # Teams readiness step already collected. Planned Resource Accounts come from the reconciled numbers.
    param([hashtable]$Config, $TeamsReadiness, [object[]]$Reconciliation, [string]$OutputPath)
    $settings = Get-LicensingSettings $Config
    if (!$settings.Enabled) { Write-Host 'Licensing: disabled by configuration.'; return $null }
    Write-Host 'Licensing: assessing Teams Phone and resource account licenses (read-only)...'
    $ds = Get-CfgValue $TeamsReadiness 'Datasets'
    $invArgs = @{ SkipUserScan = !$settings.ScanUsers; SkipTeamsScan = !$settings.ScanResourceAccounts }
    $skuDs = Get-CfgValue $ds 'Skus'
    $raDs = Get-CfgValue $ds 'ResourceAccounts'
    if ($skuDs -and $skuDs.Succeeded) { $invArgs.Skus = @($skuDs.Records) }
    else { $invArgs.SkusError = if ($skuDs -and $skuDs.Error) { [string]$skuDs.Error } else { 'Subscribed SKUs were not collected by the Teams readiness step.' } }
    if ($raDs -and $raDs.Succeeded) { $invArgs.ResourceAccounts = @($raDs.Records) }
    else { $invArgs.ResourceAccountsError = if ($raDs -and $raDs.Error) { [string]$raDs.Error } else { 'Teams resource accounts were not collected by the Teams readiness step.' } }
    $inv = Get-LicenseInventory @invArgs
    $resArgs = @{ Inventory = $inv; AdditionalPhoneUsers = $settings.AdditionalPhoneUsers; TenantId = [string]$Config.TenantId }
    if ($null -ne $settings.AdditionalResourceAccounts) { $resArgs.AdditionalResourceAccounts = $settings.AdditionalResourceAccounts }
    $domain = Get-CfgValue (Get-CfgValue $Config 'Migration') 'ResourceAccountDomain'
    if ($domain) { $resArgs.PlannedResourceAccountUpns = @(@($Reconciliation) | ForEach-Object { Get-TargetResourceAccountUpn $_.PhoneNumber $Config }) }
    $result = New-LicenseReadinessResult @resArgs
    Export-LicenseReadiness $result $OutputPath
    Write-Host "Licensing verdict: $($result.Summary.OverallVerdict)"
    $result
}

function Invoke-FullAssessment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [ValidateSet('Assess', 'Plan', 'Licensing')][string]$Mode = 'Assess',
        [Parameter(Mandatory)][string]$OutputPath,
        [switch]$SkipConnect
    )
    $problems = @(Test-AssessmentConfigSafety $Config -Mode $Mode)
    if ($problems.Count) { throw "Assessment config failed safety checks:`n - " + ($problems -join "`n - ") }
    New-Item -ItemType Directory -Force $OutputPath | Out-Null

    if ($Mode -eq 'Licensing') {
        $settings = Get-LicensingSettings $Config
        if (!$SkipConnect) { Connect-RequiredServices $Config -SkipTeams:(!$settings.ScanResourceAccounts) -SkipAzure }
        Write-Host 'Licensing-only assessment (read-only)...'
        $inv = Get-LicenseInventory -SkipUserScan:(!$settings.ScanUsers) -SkipTeamsScan:(!$settings.ScanResourceAccounts) -RequireSkus
        $resArgs = @{ Inventory = $inv; AdditionalPhoneUsers = $settings.AdditionalPhoneUsers; TenantId = [string]$Config.TenantId }
        if ($null -ne $settings.AdditionalResourceAccounts) { $resArgs.AdditionalResourceAccounts = $settings.AdditionalResourceAccounts }
        $license = New-LicenseReadinessResult @resArgs
        Export-LicenseReadiness $license $OutputPath
        $report = New-ReadinessReport -Config $Config -Mode $Mode -License $license
        Export-ReadinessReport $report $OutputPath
        Write-Host "Licensing assessment complete. Verdict: $($license.Summary.OverallVerdict). Output: $OutputPath"
        return [pscustomobject]@{ License = $license; Report = $report; OutputPath = $OutputPath }
    }

    $assessment = Invoke-ACSContactCenterAssessment -Config $Config -Mode $Mode -OutputPath $OutputPath -SkipConnect:$SkipConnect
    Write-Host 'Collecting D365 topology...'
    $d365 = Get-D365Topology -Config $Config -OutputPath $OutputPath
    $teams = Get-TeamsReadiness -Config $Config -OutputPath $OutputPath
    $license = Invoke-LicenseStep -Config $Config -TeamsReadiness $teams -Reconciliation $assessment.Reconciliation -OutputPath $OutputPath
    # Assess = inventory and readiness only. Plan = the same, plus Migration-Plan.csv/.json.
    $plan = $null
    if ($Mode -eq 'Plan') {
        Write-Host 'Building migration plan...'
        $plan = New-MigrationPlan -Config $Config -OutputPath $OutputPath -D365Topology $d365 -TeamsReadiness $teams `
            -Reconciliation $assessment.Reconciliation -DomainReadiness $assessment.DomainReadiness -LicenseReadiness $license
        Write-Host "Extended assessment and migration plan complete: $OutputPath"
    }
    else {
        Write-Host "Assessment complete (mode Assess, no migration plan): $OutputPath"
    }
    $report = New-ReadinessReport -Config $Config -Mode $Mode -Assessment $assessment -D365Topology $d365 -TeamsReadiness $teams -License $license -Plan $plan
    Export-ReadinessReport $report $OutputPath
    Write-Host "Overall readiness: $($report.OverallVerdict)"
    [pscustomobject]@{ Assessment = $assessment; D365Topology = $d365; TeamsReadiness = $teams; License = $license; Plan = $plan; Report = $report; OutputPath = $OutputPath }
}

#region Consolidated readiness report

$script:VerdictRank = @{ 'Ready' = 0; 'Not assessed' = 0; 'Manual validation required' = 1; 'Action required' = 2 }

function New-ReadinessReport {
    # Pure: one consolidated view of every area the run covered. Section status is Ready, Manual validation
    # required, Action required or Not assessed. The overall verdict is the most severe section status.
    param([hashtable]$Config, [string]$Mode, $Assessment, $D365Topology, $TeamsReadiness, $License, $Plan)
    $sections = [Collections.Generic.List[object]]::new()
    $add = { param($area, $status, $detail) $sections.Add([pscustomobject][ordered]@{ Area = $area; Status = $status; Detail = $detail }) }
    $failed = { param($statusRows) @(@($statusRows) | Where-Object { $_ -and ($_.Succeeded -eq $false -or [string]$_.Succeeded -eq 'False') }) }

    if ($Assessment) {
        $s = $Assessment.Summary
        $reconBlocked = @(@($Assessment.Reconciliation) | Where-Object BlockingIssue)
        $st = if ($reconBlocked.Count) { 'Action required' } else { 'Ready' }
        & $add 'ACS numbers and reconciliation' $st ("{0} numbers: {1} Direct Offer, {2} Direct Routing, {3} unknown. {4} with blocking issues." -f ([int]$s.DirectOffer + [int]$s.DirectRouting + [int]$s.Unknown), $s.DirectOffer, $s.DirectRouting, $s.Unknown, $reconBlocked.Count)
        $dom = @($Assessment.DomainReadiness)
        $unverified = @($dom | Where-Object DomainStatus -NE 'VerifiedExactDomain')
        $collide = @($dom | Where-Object FqdnStatus -EQ 'CollisionOrExisting')
        # An empty trunk list only means "no Direct Routing" when the SIP configuration was actually read.
        $sipError = Get-CfgValue (Get-CfgValue $Assessment 'ACS') 'SipError'
        if ($sipError) { & $add 'Domains and SBCs' 'Manual validation required' "ACS SIP configuration could not be read ($sipError). Direct Routing trunks and SBC domains were not checked, and Direct Routing numbers may show as unknown." }
        elseif (!$dom.Count) { & $add 'Domains and SBCs' 'Ready' 'No ACS Direct Routing trunks, so no SBC domains to verify.' }
        elseif ($unverified.Count) { & $add 'Domains and SBCs' 'Action required' "$($unverified.Count) of $($dom.Count) required SBC domains are not verified in Microsoft 365: $(($unverified.RequiredDomain | Sort-Object -Unique) -join ', ')." }
        elseif ($collide.Count) { & $add 'Domains and SBCs' 'Manual validation required' "$($collide.Count) SBC FQDNs already exist as Teams PSTN gateways; confirm ownership." }
        else { & $add 'Domains and SBCs' 'Ready' "All $($dom.Count) required SBC domains are verified." }
    }
    else { & $add 'ACS numbers and reconciliation' 'Not assessed' 'Not part of a licensing-only run.' }

    if ($D365Topology) {
        if (!$D365Topology.Enabled) { & $add 'D365 topology' 'Not assessed' 'D365 is not in scope (ACS → Teams only).' }
        else {
            $f = @(& $failed $D365Topology.Status)
            if ($f.Count) { & $add 'D365 topology' 'Manual validation required' "$($f.Count) D365 datasets failed to collect: $(($f.Dataset) -join ', ')." }
            else { & $add 'D365 topology' 'Ready' 'All D365 datasets collected.' }
        }
    }
    if ($TeamsReadiness) {
        $f = @(& $failed $TeamsReadiness.Status)
        if ($f.Count) { & $add 'Teams readiness' 'Manual validation required' "$($f.Count) Teams datasets failed to collect: $(($f.Dataset) -join ', ')." }
        else { & $add 'Teams readiness' 'Ready' 'All Teams datasets collected.' }
    }

    if ($License) {
        $ls = $License.Summary
        $st = switch ($ls.OverallVerdict) { 'Additional licenses required' { 'Action required' } 'Manual validation required' { 'Manual validation required' } default { 'Ready' } }
        if ($ls.SkuScan -ne 'Complete') {
            & $add 'Licensing' $st "$($ls.OverallVerdict). License capacity is unknown because subscribed SKUs could not be read ($($ls.SkuScan))."
        }
        else {
            $from = switch ($ls.AdditionalResourceAccountsSource) { 'MigrationPlan' { 'from the migration plan' } 'Config' { 'from the configuration' } 'NotVerified' { 'not counted: Teams resource accounts were not checked' } default { 'not specified' } }
            $unknown = { param($v) if ($null -eq $v) { 'unknown' } else { $v } }
            & $add 'Licensing' $st ("{0}. Phone System seats free: {1}. Resource account seats free: {2}; new resource accounts: {3} ({4}); resource seats to acquire: {5}." -f $ls.OverallVerdict, $ls.PhoneSkuUnassignedSeats, $ls.ResourceSkuUnassignedSeats, (& $unknown $ls.AdditionalResourceAccounts), $from, (& $unknown $ls.AdditionalResourceSeats))
        }
    }
    else { & $add 'Licensing' 'Not assessed' 'Licensing checks are disabled (Licensing.Enabled = false or Teams.Enabled = false).' }

    $blockers = [Collections.Generic.List[object]]::new()
    if ($Plan) {
        $waves = @($Plan.Waves)
        $blocked = @($waves | Where-Object { -not $_.Ready })
        if (!$waves.Count) { & $add 'Migration plan' 'Manual validation required' 'The plan has no numbers.' }
        elseif ($blocked.Count) { & $add 'Migration plan' 'Action required' "$($blocked.Count) of $($waves.Count) numbers are blocked." }
        else { & $add 'Migration plan' 'Ready' "All $($waves.Count) numbers are ready for approval." }
        $blocked | ForEach-Object { $_.Blockers -split '; ' } | Where-Object { $_ } | Group-Object | Sort-Object Count -Descending | ForEach-Object {
            $blockers.Add([pscustomobject][ordered]@{ Source = 'Migration plan'; Issue = $_.Name; Count = $_.Count })
        }
    }
    elseif ($Mode -ne 'Licensing') { & $add 'Migration plan' 'Not assessed' 'Assess mode: run in Plan mode to build the migration plan.' }
    if ($License) {
        foreach ($f in @($License.Findings | Where-Object Status -EQ 'Additional licenses required')) {
            $blockers.Add([pscustomobject][ordered]@{ Source = 'Licensing'; Issue = $f.Detail; Count = 1 })
        }
    }

    $overall = 'Ready'
    foreach ($sec in $sections) { if ($script:VerdictRank[$sec.Status] -gt $script:VerdictRank[$overall]) { $overall = $sec.Status } }
    $customer = Get-CfgValue (Get-CfgValue $Config 'Assessment') 'CustomerName'
    [pscustomobject][ordered]@{
        SchemaVersion   = '1.0'
        GeneratedAtUtc  = (Get-Date).ToUniversalTime().ToString('o')
        TenantId        = [string]$Config.TenantId
        CustomerName    = $customer
        Mode            = $Mode
        Scenario        = if ($Mode -eq 'Licensing') { 'Licensing only' } elseif ((Get-CfgValue (Get-CfgValue $Config 'D365') 'Enabled')) { 'ACS-D365-Teams' } else { 'ACS-Teams-Only' }
        ReadOnly        = $true
        OverallVerdict  = $overall
        Sections        = @($sections)
        Blockers        = @($blockers)
        LicenseFindings = if ($License) { @($License.Findings) } else { @() }
        Notes           = @(
            'Read-only assessment. A Ready verdict is not approval to execute any change.'
            'Licensing figures are indicative tenant-wide capacity, not a purchase recommendation.'
        )
    }
}

function ConvertTo-ReadinessMarkdown {
    param($Report)
    $l = [Collections.Generic.List[string]]::new()
    $l.Add('# Migration readiness report'); $l.Add('')
    $l.Add("- Overall verdict: $($Report.OverallVerdict)")
    if ($Report.CustomerName) { $l.Add("- Customer: $($Report.CustomerName)") }
    $l.Add("- Tenant: $($Report.TenantId)")
    $l.Add("- Scenario: $($Report.Scenario) (mode $($Report.Mode))")
    $l.Add("- Generated: $($Report.GeneratedAtUtc)"); $l.Add('')
    $l.Add('## Areas'); $l.Add('')
    foreach ($s in $Report.Sections) { $l.Add("- $($s.Area) — $($s.Status). $($s.Detail)") }
    $l.Add('')
    if (@($Report.Blockers).Count) {
        $l.Add('## Blockers to resolve'); $l.Add('')
        foreach ($b in $Report.Blockers) { $l.Add("- $($b.Source): $($b.Issue)$(if ($b.Count -gt 1) { " ($($b.Count) numbers)" })") }
        $l.Add('')
    }
    if (@($Report.LicenseFindings).Count) {
        $l.Add('## Licensing findings'); $l.Add('')
        foreach ($f in $Report.LicenseFindings) { $l.Add("- $($f.Area) — $($f.Status). $($f.Detail)") }
        $l.Add('')
    }
    $l.Add('## Notes'); $l.Add('')
    foreach ($n in $Report.Notes) { $l.Add("- $n") }
    $l -join "`n"
}

function Export-ReadinessReport {
    param($Report, [string]$OutputPath)
    $Report | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $OutputPath 'Readiness-Report.json') -Encoding utf8
    Set-Content (Join-Path $OutputPath 'Readiness-Report.md') (ConvertTo-ReadinessMarkdown $Report) -Encoding utf8
}

#endregion

Export-ModuleMember -Function Invoke-FullAssessment, Test-AssessmentConfigSafety, New-ReadinessReport, ConvertTo-ReadinessMarkdown, Export-ReadinessReport
