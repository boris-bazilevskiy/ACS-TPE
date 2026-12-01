Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Teams Phone / resource-account license readiness. Read-only.
# Ported from TPE-License-Readiness.ps1 v0.2 and split into:
#   Get-LicenseInventory       collects SKUs, users and Teams resource accounts (reuses data already collected)
#   New-LicenseReadinessResult pure: capacity, per-account checks, findings, verdict
#   Export-LicenseReadiness    writes License-*.csv/json evidence
# It never purchases, assigns, removes or changes any license.

$script:PhonePlanNames = @('MCOEV')
$script:ResourceSkuNames = @('PHONESYSTEM_VIRTUALUSER', 'MCOEV_VIRTUALUSER')
# Teams service plan names vary by cloud and product generation. Unknown names are not treated as eligible.
$script:TeamsPlanNames = @('TEAMS1', 'TEAMS_GOV', 'TEAMS1_GOV', 'TEAMS1_FACULTY', 'TEAMS1_STUDENT')

$script:Limitations = @(
    'Read-only inventory, not a full TPE migration certification.'
    'Incremental inputs are NEW accounts needing licenses, not total post-migration accounts.'
    'Existing user license re-use cannot be assessed without a target-user roster.'
    'Recognized Teams plan names may not cover every government/legacy variant.'
    'Only matched Teams application instances can be validated; unmatched instances require manual review.'
    'No PSTN, Direct Routing, Operator Connect, Calling Plan, number porting, or AA/CQ topology checks.'
    'SKU seat capacity does not guarantee availability to a particular target user.'
    'Resource account licenses may be available at zero cost but must still be acquired and assigned.'
)

function Get-LicProp($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { if ($Object.Contains($Name)) { return $Object[$Name] } else { return $null } }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { $p.Value } else { $null }
}

function Get-LicensingSettings {
    # Reads the optional "Licensing" config section. Licensing runs whenever the Teams assessment is enabled
    # (Teams.Enabled, default true), unless Licensing.Enabled is explicitly false.
    param([hashtable]$Config)
    $l = Get-LicProp $Config 'Licensing'
    $teamsEnabled = Get-LicProp (Get-LicProp $Config 'Teams') 'Enabled'
    $enabled = (Get-LicProp $l 'Enabled')
    $addRa = Get-LicProp $l 'AdditionalResourceAccounts'
    [pscustomobject]@{
        Enabled                    = ($teamsEnabled -ne $false) -and ($enabled -ne $false)
        AdditionalPhoneUsers       = [int](Get-LicProp $l 'AdditionalPhoneUsers')
        # null / empty = derive from the migration plan (planned Resource Accounts that do not exist yet).
        AdditionalResourceAccounts = if ($null -eq $addRa -or [string]$addRa -eq '') { $null } else { [int]$addRa }
        ScanUsers                  = (Get-LicProp $l 'ScanUsers') -ne $false
        ScanResourceAccounts       = (Get-LicProp $l 'ScanResourceAccounts') -ne $false
    }
}

function Get-LicenseInventory {
    # Collects what the license checks need. SKUs and Teams resource accounts already collected by the Teams
    # readiness step are reused (pass -Skus / -ResourceAccounts); only missing data is queried.
    # Uses the existing Graph/Teams sign-in; Directory.Read.All covers subscribed SKUs and users.
    [CmdletBinding()]
    param(
        [object[]]$Skus,
        # Set when the caller tried to read SKUs and failed; the SKU scan is then recorded as unavailable.
        [string]$SkusError,
        # Users can be supplied (demo data, tests); otherwise they are read from Graph unless -SkipUserScan.
        [object[]]$Users,
        [object[]]$ResourceAccounts,
        [string]$ResourceAccountsError,
        [switch]$SkipUserScan,
        [switch]$SkipTeamsScan,
        # Licensing-only runs have nothing to report without SKUs, so a SKU failure stops them.
        [switch]$RequireSkus
    )
    $inv = [ordered]@{ SkuScan = 'Not attempted'; UserScan = 'Not attempted'; TeamsScan = 'Not attempted'; Skus = @(); Users = @(); Instances = @() }

    if ($PSBoundParameters.ContainsKey('Skus')) { $inv.Skus = @($Skus); $inv.SkuScan = 'Complete' }
    elseif ($SkusError) {
        if ($RequireSkus) { throw "Could not read subscribed SKUs: $SkusError" }
        $inv.SkuScan = "Unavailable: $SkusError"
    }
    else {
        try {
            Import-Module Microsoft.Graph.Identity.DirectoryManagement -ErrorAction Stop
            $inv.Skus = @(Get-MgSubscribedSku -All -ErrorAction Stop)
            $inv.SkuScan = 'Complete'
        }
        catch {
            if ($RequireSkus) { throw "Could not read subscribed SKUs: $($_.Exception.Message)" }
            $inv.SkuScan = "Unavailable: $($_.Exception.Message)"
        }
    }

    if ($SkipUserScan) { $inv.UserScan = 'Skipped' }
    elseif ($PSBoundParameters.ContainsKey('Users')) { $inv.Users = @($Users); $inv.UserScan = 'Complete' }
    else {
        Write-Host 'Licensing: reading user license assignments (in memory only, no roster is exported)...'
        try {
            Import-Module Microsoft.Graph.Users -ErrorAction Stop
            $inv.Users = @(Get-MgUser -All -Property 'Id,AssignedLicenses,AccountEnabled' -ErrorAction Stop |
                    ForEach-Object { [pscustomobject]@{ Id = [string]$_.Id; AssignedLicenses = @($_.AssignedLicenses); AccountEnabled = $_.AccountEnabled } })
            $inv.UserScan = 'Complete'
        }
        catch {
            if ($RequireSkus) { throw "Could not read users: $($_.Exception.Message)" }
            $inv.UserScan = "Unavailable: $($_.Exception.Message)"
        }
    }

    if ($SkipTeamsScan) { $inv.TeamsScan = 'Skipped' }
    elseif ($PSBoundParameters.ContainsKey('ResourceAccounts') -or $ResourceAccountsError) {
        if ($ResourceAccountsError) { $inv.TeamsScan = "Unavailable: $ResourceAccountsError" }
        else { $inv.Instances = @($ResourceAccounts); $inv.TeamsScan = 'Complete' }
    }
    else {
        try {
            if (!(Get-Module -ListAvailable -Name MicrosoftTeams)) { throw 'MicrosoftTeams module not installed' }
            Import-Module MicrosoftTeams -ErrorAction Stop
            $inv.Instances = @(Get-CsOnlineApplicationInstance -ErrorAction Stop)
            $inv.TeamsScan = 'Complete'
        }
        catch { $inv.TeamsScan = "Unavailable: $($_.Exception.Message)" }
    }
    [pscustomobject]$inv
}

function Test-SkuHasPlan($Sku, [string[]]$Names) {
    @(@(Get-LicProp $Sku 'ServicePlans') | Where-Object { $_ -and $Names -contains [string](Get-LicProp $_ 'ServicePlanName') }).Count -gt 0
}

function New-LicenseCapacity {
    # Pure: seat capacity from subscribed SKUs. Only SKUs with CapabilityStatus = Enabled count.
    param([object[]]$Skus)
    $rows = @(foreach ($s in @($Skus)) {
            if (!$s) { continue }
            $part = [string](Get-LicProp $s 'SkuPartNumber')
            $enabledSeats = [int](Get-LicProp (Get-LicProp $s 'PrepaidUnits') 'Enabled')
            $consumed = [int](Get-LicProp $s 'ConsumedUnits')
            [pscustomobject][ordered]@{
                SkuPartNumber          = $part
                SkuId                  = [string](Get-LicProp $s 'SkuId')
                PhoneSystemIncluded    = (Test-SkuHasPlan $s $script:PhonePlanNames)
                TeamsIncluded          = (Test-SkuHasPlan $s $script:TeamsPlanNames)
                ResourceAccountLicense = ($script:ResourceSkuNames -contains $part)
                EnabledSeats           = $enabledSeats
                ConsumedSeats          = $consumed
                UnassignedSeats        = [math]::Max(0, $enabledSeats - $consumed)
                CapabilityStatus       = [string](Get-LicProp $s 'CapabilityStatus')
                ServicePlans           = (@(@(Get-LicProp $s 'ServicePlans') | Where-Object { $_ } | ForEach-Object { Get-LicProp $_ 'ServicePlanName' }) -join ';')
            }
        })
    $phone = @($rows | Where-Object { $_.PhoneSystemIncluded -and -not $_.ResourceAccountLicense -and $_.CapabilityStatus -eq 'Enabled' })
    $res = @($rows | Where-Object { $_.ResourceAccountLicense -and $_.CapabilityStatus -eq 'Enabled' })
    # Plain loop: Measure-Object returns nothing for empty input (a tenant with no Phone or resource SKUs).
    $sum = { param($r, $p) $t = 0; foreach ($x in @($r)) { $t += [int]$x.$p }; $t }
    [pscustomobject]@{
        SkuRows           = $rows
        PhonePurchased    = & $sum $phone 'EnabledSeats'
        PhoneAssigned     = & $sum $phone 'ConsumedSeats'
        PhoneFree         = & $sum $phone 'UnassignedSeats'
        ResourcePurchased = & $sum $res 'EnabledSeats'
        ResourceAssigned  = & $sum $res 'ConsumedSeats'
        ResourceFree      = & $sum $res 'UnassignedSeats'
    }
}

function New-LicenseReadinessResult {
    # Pure: turns an inventory into findings and a summary, following the v0.2 script's rules.
    # AdditionalResourceAccounts can come from the config (explicit) or from the migration plan
    # (PlannedResourceAccountUpns that do not exist in Teams yet).
    param(
        [Parameter(Mandatory)]$Inventory,
        [int]$AdditionalPhoneUsers = 0,
        [Nullable[int]]$AdditionalResourceAccounts,
        [string[]]$PlannedResourceAccountUpns,
        [string]$TenantId
    )
    $findings = [Collections.Generic.List[object]]::new()
    $add = { param($a, $s, $d) $findings.Add([pscustomobject][ordered]@{ Area = $a; Status = $s; Detail = $d }) }
    $skuOk = $Inventory.SkuScan -eq 'Complete'
    $cap = New-LicenseCapacity $Inventory.Skus
    if (!$skuOk) { & $add 'SKU inventory' 'Manual validation required' "Subscribed SKUs could not be read ($($Inventory.SkuScan)); license capacity is unknown." }

    # --- Per-user entitlement (in memory; no roster exported) ---------------------------------------
    $skuMap = @{}
    foreach ($s in @($Inventory.Skus)) { if ($s) { $skuMap[[string](Get-LicProp $s 'SkuId')] = $s } }
    $usersById = @{}; $resourceLicensed = @{}
    $effectivePhone = $null; $phoneWithoutTeams = $null; $assignedResource = $null
    # License assignments are SKU IDs; without the SKU list they cannot be interpreted, so no conclusions are drawn.
    if ($Inventory.UserScan -eq 'Complete' -and !$skuOk) {
        & $add 'Teams entitlement' 'Manual validation required' 'Subscribed SKUs could not be read, so user license assignments cannot be interpreted.'
    }
    elseif ($Inventory.UserScan -eq 'Complete') {
        $effectivePhone = 0; $phoneWithoutTeams = 0; $assignedResource = 0
        foreach ($u in @($Inventory.Users)) {
            $uid = [string](Get-LicProp $u 'Id')
            $usersById[$uid] = $u
            $hasPhone = $false; $hasTeams = $false; $hasResource = $false
            foreach ($lic in @(Get-LicProp $u 'AssignedLicenses')) {
                if (!$lic) { continue }
                $key = [string](Get-LicProp $lic 'SkuId')
                if (!$skuMap.ContainsKey($key)) { continue }
                $s = $skuMap[$key]
                $disabled = @(@(Get-LicProp $lic 'DisabledPlans') | ForEach-Object { [string]$_ })
                foreach ($p in @(Get-LicProp $s 'ServicePlans')) {
                    if (!$p -or $disabled -contains [string](Get-LicProp $p 'ServicePlanId')) { continue }
                    $pn = [string](Get-LicProp $p 'ServicePlanName')
                    if ($script:PhonePlanNames -contains $pn) { $hasPhone = $true }
                    if ($script:TeamsPlanNames -contains $pn) { $hasTeams = $true }
                }
                if ($script:ResourceSkuNames -contains [string](Get-LicProp $s 'SkuPartNumber')) { $hasResource = $true }
            }
            if ($hasPhone) { $effectivePhone++; if (!$hasTeams) { $phoneWithoutTeams++ } }
            if ($hasResource) { $assignedResource++; $resourceLicensed[$uid] = $true }
        }
        if ($phoneWithoutTeams -gt 0) { & $add 'Teams entitlement' 'Manual validation required' "$phoneWithoutTeams accounts with Phone System have no recognized enabled Teams service plan; check cloud-specific plans and user licensing." }
        else { & $add 'Teams entitlement' 'Ready' 'No missing recognized Teams service plan among accounts with Phone System in the scanned directory.' }
    }
    elseif ($Inventory.UserScan -eq 'Skipped') { & $add 'Teams entitlement' 'Manual validation required' 'User entitlement scan skipped; cannot verify Teams entitlement or unique licensed users.' }
    else { & $add 'Teams entitlement' 'Manual validation required' "User entitlement scan unavailable ($($Inventory.UserScan))." }

    # --- Teams resource accounts --------------------------------------------------------------------
    $resourceAccounts = [Collections.Generic.List[object]]::new()
    $instanceCount = $null; $resourceMissing = $null; $signInEnabled = $null; $unmatched = 0
    if ($Inventory.TeamsScan -eq 'Complete') {
        $instanceCount = @($Inventory.Instances).Count
        if ($Inventory.UserScan -ne 'Complete') {
            & $add 'Resource account validation' 'Manual validation required' 'Teams resource accounts discovered but user licensing scan was not completed.'
        }
        elseif (!$skuOk) {
            & $add 'Resource account validation' 'Manual validation required' 'Teams resource accounts discovered, but subscribed SKUs could not be read, so their licenses cannot be checked.'
        }
        else {
            $resourceMissing = 0; $signInEnabled = 0
            foreach ($inst in @($Inventory.Instances)) {
                $id = [string](Get-LicProp $inst 'ObjectId')
                if ([string]::IsNullOrWhiteSpace($id)) { $id = [string](Get-LicProp $inst 'Identity') }
                $upn = [string](Get-LicProp $inst 'UserPrincipalName')
                if (!$usersById.ContainsKey($id)) {
                    # Teams Identity is not guaranteed to be an Entra object ID. Avoid false unlicensed claims.
                    $unmatched++
                    $resourceAccounts.Add([pscustomobject]@{ UserPrincipalName = $upn; ObjectId = $id; Matched = $false; Licensed = $null; SignInEnabled = $null })
                    & $add 'Resource account validation' 'Manual validation required' "Cannot match Teams resource instance to Graph account ID ($id)."
                    continue
                }
                $licensed = $resourceLicensed.ContainsKey($id)
                $signIn = (Get-LicProp $usersById[$id] 'AccountEnabled') -eq $true
                if (!$licensed) { $resourceMissing++ }
                if ($signIn) { $signInEnabled++ }
                $resourceAccounts.Add([pscustomobject]@{ UserPrincipalName = $upn; ObjectId = $id; Matched = $true; Licensed = $licensed; SignInEnabled = $signIn })
            }
            if ($resourceMissing -gt 0) { & $add 'Resource account validation' 'Additional licenses required' "$resourceMissing matched Teams resource accounts lack a recognized resource account SKU assignment." }
            elseif ($unmatched -gt 0) { & $add 'Resource account validation' 'Manual validation required' "$unmatched resource accounts could not be matched to Entra IDs; validation is incomplete." }
            elseif ($instanceCount -eq 0) { & $add 'Resource account validation' 'Manual validation required' 'No Teams application instances returned; confirm scope and expected voice applications.' }
            else { & $add 'Resource account validation' 'Ready' 'All matched Teams resource accounts have a recognized resource account SKU.' }
            if ($signInEnabled -gt 0) { & $add 'Resource account sign-in' 'Manual validation required' "$signInEnabled resource accounts have sign-in enabled; resource accounts should be disabled for sign-in." }
        }
    }
    elseif ($Inventory.TeamsScan -eq 'Skipped') { & $add 'Resource account validation' 'Manual validation required' 'Teams scan skipped; existing resource accounts were not validated.' }
    else { & $add 'Resource account validation' 'Manual validation required' "Teams scan unavailable: $($Inventory.TeamsScan -replace '^Unavailable: ', '')" }

    # --- Incremental demand ---------------------------------------------------------------------------
    $existingUpns = @{}
    foreach ($inst in @($Inventory.Instances)) { $u = [string](Get-LicProp $inst 'UserPrincipalName'); if ($u) { $existingUpns[$u.ToLowerInvariant()] = $true } }
    $plannedNew = @(@($PlannedResourceAccountUpns) | Where-Object { $_ -and -not $existingUpns.ContainsKey(([string]$_).ToLowerInvariant()) } | Sort-Object -Unique)
    $raSource = 'Config'
    if ($null -eq $AdditionalResourceAccounts) {
        if (!$PSBoundParameters.ContainsKey('PlannedResourceAccountUpns')) { $AdditionalResourceAccounts = 0; $raSource = 'NotSpecified' }
        elseif ($Inventory.TeamsScan -eq 'Complete') { $AdditionalResourceAccounts = $plannedNew.Count; $raSource = 'MigrationPlan' }
        else {
            # Without the list of existing Teams resource accounts, every planned account would look new.
            $raSource = 'NotVerified'
        }
    }

    # Gaps are only meaningful against known capacity and known demand; otherwise they stay unknown (null).
    $phoneGap = if ($skuOk) { [math]::Max(0, $AdditionalPhoneUsers - $cap.PhoneFree) } else { $null }
    $resourceGap = if ($skuOk -and $null -ne $AdditionalResourceAccounts) { [math]::Max(0, [int]$AdditionalResourceAccounts - $cap.ResourceFree) } else { $null }
    if (!$skuOk) { & $add 'Incremental Phone capacity' 'Manual validation required' 'License capacity unknown because subscribed SKUs could not be read.' }
    elseif ($phoneGap -gt 0) { & $add 'Incremental Phone capacity' 'Additional licenses required' "At least $phoneGap more Phone System seats indicated by the incremental target; verify eligible SKU types and user overlap." }
    elseif ($AdditionalPhoneUsers -gt 0) { & $add 'Incremental Phone capacity' 'Manual validation required' 'Spare Phone System seats cover the numeric target, but target-user entitlement and SKU applicability are not validated.' }
    else { & $add 'Incremental Phone capacity' 'Manual validation required' 'No incremental Phone users specified.' }

    $raFrom = if ($raSource -eq 'MigrationPlan') { ' (planned Resource Accounts that do not exist in Teams yet)' } else { '' }
    if (!$skuOk) { & $add 'Incremental resource capacity' 'Manual validation required' 'License capacity unknown because subscribed SKUs could not be read.' }
    elseif ($raSource -eq 'NotVerified') { & $add 'Incremental resource capacity' 'Manual validation required' "New resource accounts could not be counted from the migration plan because existing Teams resource accounts were not checked ($($Inventory.TeamsScan)). Set Licensing.AdditionalResourceAccounts or rerun with the Teams scan." }
    elseif ($resourceGap -gt 0) { & $add 'Incremental resource capacity' 'Additional licenses required' "$resourceGap additional resource account seats need to be acquired (may be zero cost) for $AdditionalResourceAccounts new accounts$raFrom." }
    elseif ($AdditionalResourceAccounts -gt 0) { & $add 'Incremental resource capacity' 'Ready' "Unassigned resource account seats cover $AdditionalResourceAccounts new accounts$raFrom." }
    elseif ($raSource -eq 'MigrationPlan') { & $add 'Incremental resource capacity' 'Ready' 'All Resource Accounts in the migration plan already exist; no new resource account seats needed.' }
    else { & $add 'Incremental resource capacity' 'Manual validation required' 'No incremental resource accounts specified.' }

    $verdict = if (@($findings | Where-Object Status -EQ 'Additional licenses required').Count) { 'Additional licenses required' }
    elseif (@($findings | Where-Object Status -EQ 'Manual validation required').Count) { 'Manual validation required' } else { 'Ready' }

    $summary = [ordered]@{
        TimestampUtc                              = (Get-Date).ToUniversalTime().ToString('o')
        TenantId                                  = $TenantId
        ReadOnly                                  = $true
        SkuScan                                   = $Inventory.SkuScan
        UserScan                                  = $Inventory.UserScan
        TeamsScan                                 = $Inventory.TeamsScan
        AdditionalPhoneUsers                      = $AdditionalPhoneUsers
        AdditionalResourceAccounts                = if ($null -ne $AdditionalResourceAccounts) { [int]$AdditionalResourceAccounts } else { $null }
        AdditionalResourceAccountsSource          = $raSource
        PhoneSkuPurchasedSeats                    = if ($skuOk) { $cap.PhonePurchased } else { $null }
        PhoneSkuAssignedSeats                     = if ($skuOk) { $cap.PhoneAssigned } else { $null }
        PhoneSkuUnassignedSeats                   = if ($skuOk) { $cap.PhoneFree } else { $null }
        UniqueAccountsWithEnabledPhonePlan        = $effectivePhone
        PhoneAccountsWithoutRecognizedTeamsPlan   = $phoneWithoutTeams
        ResourceSkuPurchasedSeats                 = if ($skuOk) { $cap.ResourcePurchased } else { $null }
        ResourceSkuAssignedSeats                  = if ($skuOk) { $cap.ResourceAssigned } else { $null }
        ResourceSkuUnassignedSeats                = if ($skuOk) { $cap.ResourceFree } else { $null }
        AccountsAssignedResourceSku               = $assignedResource
        TeamsResourceInstances                    = $instanceCount
        MatchedResourceInstancesMissingLicense    = $resourceMissing
        MatchedResourceInstancesWithSignInEnabled = $signInEnabled
        IndicativeAdditionalPhoneSeats            = $phoneGap
        AdditionalResourceSeats                   = $resourceGap
        OverallVerdict                            = $verdict
        Limitations                               = $script:Limitations
    }
    [pscustomobject]@{
        Summary          = $summary
        Findings         = @($findings)
        SkuRows          = $cap.SkuRows
        Capacity         = $cap
        # In memory only (for migration planning); not exported.
        ResourceAccounts = @($resourceAccounts)
    }
}

function Export-LicenseReadiness {
    param($Result, [string]$OutputPath)
    New-Item -ItemType Directory -Force $OutputPath | Out-Null
    $write = {
        param($rows, $name)
        $p = Join-Path $OutputPath $name
        if (@($rows).Count) { @($rows) | Export-Csv $p -NoTypeInformation -Encoding utf8BOM } else { Set-Content $p 'No matching rows' -Encoding utf8 }
    }
    & $write $Result.SkuRows 'License-SKU-Inventory.csv'
    & $write $Result.Findings 'License-Readiness-Findings.csv'
    $Result.Summary | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $OutputPath 'License-Readiness-Summary.json') -Encoding utf8
    $Result.Summary.GetEnumerator() | Where-Object Key -NE 'Limitations' | ForEach-Object { [pscustomobject]@{ Metric = $_.Key; Value = $_.Value } } |
        Export-Csv (Join-Path $OutputPath 'License-Readiness-Summary.csv') -NoTypeInformation -Encoding utf8BOM
}

function Write-LicensingConfigFile {
    # Writes the config for a licensing-only run. Licensing never uses ACS or D365, so only the sections it
    # needs are written, which keeps the ACS access key out of temporary files. The file is created new and,
    # on macOS/Linux, readable by the current user only (Windows temp folders are already per-user).
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Config, [Parameter(Mandatory)][string]$Path)
    $keep = [ordered]@{}
    foreach ($k in 'TenantId', 'Assessment', 'Migration', 'Porting', 'Teams', 'Licensing', 'Auth') {
        if ($Config.Contains($k)) { $keep[$k] = $Config[$k] }
    }
    $opts = [IO.FileStreamOptions]::new()
    $opts.Mode = [IO.FileMode]::CreateNew
    $opts.Access = [IO.FileAccess]::Write
    if (!$IsWindows) { $opts.UnixCreateMode = [IO.UnixFileMode]'UserRead, UserWrite' }
    $writer = [IO.StreamWriter]::new([IO.FileStream]::new($Path, $opts), [Text.UTF8Encoding]::new($false))
    try { $writer.Write(($keep | ConvertTo-Json -Depth 20)) } finally { $writer.Dispose() }
}

Export-ModuleMember -Function Write-LicensingConfigFile, Get-LicensingSettings, Get-LicenseInventory, New-LicenseCapacity, New-LicenseReadinessResult, Export-LicenseReadiness
