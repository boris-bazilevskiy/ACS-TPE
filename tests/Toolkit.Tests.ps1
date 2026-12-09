#requires -Version 7.2
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Offline tests: no tenant, no network. Run with: Invoke-Pester ./tests

BeforeAll {
    $script:root = Split-Path -Parent $PSScriptRoot
    foreach ($m in 'MigrationToolkit', 'D365Topology', 'TeamsReadiness', 'MigrationPlan', 'LicenseReadiness', 'AssessmentRunner', 'TpeProvisioning', 'TpeRollback') {
        Import-Module "$root/src/$m.psm1" -Force -DisableNameChecking
    }
    Import-Module "$root/web/WebUI.psm1" -Force -DisableNameChecking
    function New-SafeConfig {
        $c = Get-Content "$root/config/config.acs-teams-only.sample.json" -Raw | ConvertFrom-Json -AsHashtable
        $c.ACS.ConnectionString = 'endpoint=https://x.communication.azure.com/;accesskey=dGVzdA=='
        $c
    }
}

Describe 'Reconciliation' {
    It 'classifies purchased numbers as Direct Offer and route matches as Direct Routing (ACS-only)' {
        $acs = [pscustomobject]@{
            PurchasedNumbers = @([pscustomobject]@{ phoneNumber = '+12065550100' })
            Sip              = [pscustomobject]@{ routes = @([pscustomobject]@{ numberPattern = '^\+1425555\d{4}$' }) }
        }
        $r = @(New-Reconciliation -ACSInventory $acs -D365Records @() -D365Enabled $false)
        $r.Count | Should -Be 1
        $r[0].SourceModel | Should -Be 'ACS Direct Offer'
        $r[0].D365Status | Should -Be 'NotApplicable'
        $r[0].BlockingIssue | Should -BeNullOrEmpty
    }
    It 'flags numbers missing from D365 and unknown numbers when D365 is enabled' {
        $acs = [pscustomobject]@{
            PurchasedNumbers = @([pscustomobject]@{ phoneNumber = '+12065550100' })
            Sip              = [pscustomobject]@{ routes = @([pscustomobject]@{ numberPattern = '^\+1425555\d{4}$' }) }
        }
        $d365 = @(
            [pscustomobject]@{ msdyn_phonenumber = '+1 (425) 555-0110'; msdyn_ocphonenumberid = 'a' }
            [pscustomobject]@{ msdyn_phonenumber = '0018005550199'; msdyn_ocphonenumberid = 'b' }
        )
        $r = @(New-Reconciliation -ACSInventory $acs -D365Records $d365 -D365Enabled $true) | Sort-Object PhoneNumber
        ($r | Where-Object PhoneNumber -EQ '+12065550100').BlockingIssue | Should -Be 'Missing from D365'
        ($r | Where-Object PhoneNumber -EQ '+14255550110').SourceModel | Should -Be 'ACS Direct Routing'
        ($r | Where-Object PhoneNumber -EQ '+18005550199').SourceModel | Should -Be 'Unknown'
    }
}

Describe 'SIP trunks and domain readiness' {
    It 'reads ACS trunks returned as a dictionary keyed by FQDN' {
        $acs = [pscustomobject]@{ Sip = [pscustomobject]@{ trunks = [pscustomobject]@{ 'sbc1.contoso.com' = [pscustomobject]@{ sipSignalingPort = 5061 } } } }
        $t = @(Get-SipTrunks $acs)
        $t.Count | Should -Be 1
        $t[0].fqdn | Should -Be 'sbc1.contoso.com'
        $t[0].sipSignalingPort | Should -Be 5061
    }
    It 'still accepts trunks returned as an array' {
        $acs = [pscustomobject]@{ Sip = [pscustomobject]@{ trunks = @([pscustomobject]@{ fqdn = 'a.contoso.com' }, [pscustomobject]@{ fqdn = 'b.contoso.com' }) } }
        @(Get-SipTrunks $acs).Count | Should -Be 2
    }
    It 'returns no trunks when SIP data is missing' {
        @(Get-SipTrunks ([pscustomobject]@{ Sip = $null })).Count | Should -Be 0
    }
    It 'reports verified, unverified and missing domains and gateway collisions' {
        $trunks = @([pscustomobject]@{ fqdn = 'sbc1.contoso.com' }, [pscustomobject]@{ fqdn = 'sbc.fabrikam.net' }, [pscustomobject]@{ fqdn = 'sbc.northwind.org' })
        $rows = @(Get-M365Readiness -Trunks $trunks -Domains @(
                [pscustomobject]@{ Id = 'contoso.com'; IsVerified = $true }
                [pscustomobject]@{ Id = 'fabrikam.net'; IsVerified = $false }
            ) -Gateways @([pscustomobject]@{ Identity = 'sbc1.contoso.com' }))
        ($rows | Where-Object SbcFqdn -EQ 'sbc1.contoso.com').DomainStatus | Should -Be 'VerifiedExactDomain'
        ($rows | Where-Object SbcFqdn -EQ 'sbc1.contoso.com').FqdnStatus | Should -Be 'CollisionOrExisting'
        ($rows | Where-Object SbcFqdn -EQ 'sbc.fabrikam.net').DomainStatus | Should -Be 'RegisteredButUnverified'
        ($rows | Where-Object SbcFqdn -EQ 'sbc.northwind.org').DomainStatus | Should -Be 'Missing'
    }
}

Describe 'Assessment config safety' {
    It 'accepts a complete read-only config' {
        @(Test-AssessmentConfigSafety (New-SafeConfig)).Count | Should -Be 0
    }
    It 'rejects AllowExecution = true' {
        $c = New-SafeConfig; $c.Migration.AllowExecution = $true
        (Test-AssessmentConfigSafety $c) -join ' ' | Should -Match 'AllowExecution'
    }
    It 'rejects the REPLACE_ME placeholder key' {
        $c = New-SafeConfig; $c.ACS.ConnectionString = 'endpoint=https://x/;accesskey=REPLACE_ME'
        (Test-AssessmentConfigSafety $c) -join ' ' | Should -Match 'REPLACE_ME'
    }
    It 'refuses to start an assessment with unsafe flags' {
        $c = New-SafeConfig; $c.Assessment.ReadOnly = $false
        { Invoke-FullAssessment -Config $c -OutputPath (Join-Path $TestDrive 'x') -SkipConnect } | Should -Throw '*safety checks*'
    }
    It 'validates the Auth method' {
        $c = New-SafeConfig; $c.Auth = @{ Method = 'Certificate' }
        { Get-AuthSettings $c } | Should -Throw '*ClientId*'
        $c.Auth = @{ Method = 'DeviceCode' }
        (Get-AuthSettings $c).Method | Should -Be 'DeviceCode'
        (Get-AuthSettings (New-SafeConfig)).Method | Should -Be 'Interactive'
    }
}

Describe 'Demo assessment (full offline pipeline)' {
    BeforeAll {
        $script:out = Join-Path $TestDrive 'demo'
        & (Get-Process -Id $PID).Path -NoProfile -File "$root/tools/New-DemoAssessment.ps1" -OutputPath $out | Out-Null
    }
    It 'writes the standard evidence files' {
        foreach ($f in 'Assessment-Summary.json', 'Number-Reconciliation.csv', 'Domain-And-FQDN-Readiness.csv', 'Teams-Readiness-Status.csv',
            'D365-Topology-Status.csv', 'Migration-Plan.csv', 'Migration-Plan.json', 'DirectOffer-Porting-Package.csv', 'Customer-Domain-Steps.md') {
            Join-Path $out $f | Should -Exist
        }
    }
    It 'keeps the read-only safety markers' {
        (Get-Content "$out/Assessment-Summary.json" -Raw | ConvertFrom-Json).ReadOnly | Should -BeTrue
        (Get-Content "$out/Migration-Plan.json" -Raw | ConvertFrom-Json).ExecutionAllowed | Should -BeFalse
    }
    It 'produces the expected blockers' {
        $plan = Import-Csv "$out/Migration-Plan.csv"
        $plan.Count | Should -Be 8
        ($plan | Where-Object PhoneNumber -EQ '+12065550102').Blockers | Should -Match 'already assigned'
        ($plan | Where-Object PhoneNumber -EQ '+14255550110').Blockers | Should -Match 'domain not verified'
        @($plan | Where-Object Ready -EQ 'True').Count | Should -Be 3
    }
}

Describe 'Web UI helpers' {
    It 'rejects path traversal in names' {
        { Get-ToolkitPath $root config '../secret.json' } | Should -Throw
        { Get-ToolkitPath $root output '..' } | Should -Throw
        { Get-ToolkitPath $root config 'a/b.json' } | Should -Throw
        Get-ToolkitPath $root config 'ok-name.json' | Should -BeLike '*config*ok-name.json'
    }
    It 'masks the ACS access key and keeps it on save' {
        $tmpRoot = Join-Path $TestDrive 'kit'
        New-Item -ItemType Directory "$tmpRoot/config", "$tmpRoot/output" -Force | Out-Null
        Copy-Item "$root/config/config.acs-teams-only.sample.json" "$tmpRoot/config/"
        $name = New-ConfigFromTemplate $tmpRoot 'cust' 'config.acs-teams-only.sample.json'
        $cfg = (Get-ConfigDetail $tmpRoot $name).config
        $cfg.ACS.ConnectionString = 'endpoint=https://x/;accesskey=c2VjcmV0'
        $cfg.Migration.AllowExecution = $true
        $saved = Save-Config $tmpRoot $name $cfg
        $saved.config.ACS.ConnectionString | Should -Be 'endpoint=https://x/;accesskey=********'
        $saved.config.Migration.AllowExecution | Should -BeFalse
        # Re-saving the masked value keeps the stored key.
        $null = Save-Config $tmpRoot $name $saved.config
        (Get-Content "$tmpRoot/config/$name" -Raw) | Should -Match 'accesskey=c2VjcmV0'
    }
    It 'lists configs that are missing optional fields' {
        $tmpRoot = Join-Path $TestDrive 'sparse'
        New-Item -ItemType Directory "$tmpRoot/config", "$tmpRoot/output" -Force | Out-Null
        '{"TenantId":"11111111-1111-1111-1111-111111111111","ACS":{"ConnectionString":"endpoint=https://x/;accesskey=a2V5"},"Assessment":{},"D365":{}}' | Set-Content "$tmpRoot/config/sparse.json"
        $list = Get-ConfigList $tmpRoot
        $list.configs.Count | Should -Be 1
        $list.configs[0].customer | Should -BeNullOrEmpty
        $list.configs[0].scenario | Should -Be 'ACS → Teams only'
    }
    It 'refuses to overwrite samples or provisioning input' {
        { New-ConfigFromTemplate $root 'tpe-provisioning-input' 'config.sample.json' } | Should -Throw
    }
}

Describe 'Access key masking (Copilot review)' {
    BeforeAll {
        function New-Kit {
            $k = Join-Path $TestDrive ([guid]::NewGuid().Guid)
            New-Item -ItemType Directory "$k/config", "$k/output" -Force | Out-Null
            Copy-Item "$root/config/config.acs-teams-only.sample.json" "$k/config/"
            $k
        }
    }
    It 'masks a key written with spaces or different case and keeps it on save' {
        $kit = New-Kit
        $name = New-ConfigFromTemplate $kit 'ws' 'config.acs-teams-only.sample.json'
        $raw = Get-Content "$kit/config/$name" -Raw | ConvertFrom-Json -AsHashtable
        $raw.ACS.ConnectionString = 'endpoint=https://x/; AccessKey = c2VjcmV0'
        $raw | ConvertTo-Json -Depth 20 | Set-Content "$kit/config/$name"
        $shown = (Get-ConfigDetail $kit $name).config
        $shown.ACS.ConnectionString | Should -Not -Match 'c2VjcmV0'
        $shown.ACS.ConnectionString | Should -Match 'accesskey=\*{8}'
        $null = Save-Config $kit $name $shown
        (Get-Content "$kit/config/$name" -Raw | ConvertFrom-Json).ACS.ConnectionString | Should -Match 'accesskey=c2VjcmV0'
    }
    It 'refuses a masked key when no key is stored' {
        $kit = New-Kit
        $name = New-ConfigFromTemplate $kit 'nokey' 'config.acs-teams-only.sample.json'
        $c = (Get-ConfigDetail $kit $name).config
        $c.ACS.ConnectionString = 'endpoint=https://x/;accesskey=********'
        { Save-Config $kit $name $c } | Should -Throw '*No stored access key*'
    }
}

Describe 'Run status and reservation (Copilot review)' {
    BeforeAll {
        function New-Kit {
            $k = Join-Path $TestDrive ([guid]::NewGuid().Guid)
            New-Item -ItemType Directory "$k/config", "$k/output" -Force | Out-Null
            $k
        }
    }
    It 'gives runs started in the same second different folders' {
        $kit = New-Kit
        InModuleScope WebUI -Parameters @{ Kit = $kit } {
            $a = New-RunDirectory $Kit '20260101-000000'
            $b = New-RunDirectory $Kit '20260101-000000'
            $a | Should -Not -Be $b
            Split-Path $b -Leaf | Should -Be '20260101-000000-2'
        }
    }
    It 'refuses to start while another run is running' {
        $kit = New-Kit
        $c = New-SafeConfig
        $c | ConvertTo-Json -Depth 20 | Set-Content "$kit/config/c.json"
        New-Item -ItemType Directory "$kit/output/busy" | Out-Null
        @{ Status = 'Running'; Pid = $PID; StartedAtUtc = (Get-Date).ToUniversalTime().ToString('o') } | ConvertTo-Json | Set-Content "$kit/output/busy/run-status.json"
        { Start-AssessmentRun $kit 'c.json' 'Plan' } | Should -Throw '*still running*'
    }
    It 'marks a reserved run whose process never started as Interrupted' {
        $kit = New-Kit
        New-Item -ItemType Directory "$kit/output/stale" | Out-Null
        @{ Status = 'Running'; Pid = $null; StartedAtUtc = (Get-Date).ToUniversalTime().AddMinutes(-10).ToString('o') } | ConvertTo-Json | Set-Content "$kit/output/stale/run-status.json"
        (Get-RunList $kit | Where-Object id -EQ 'stale').status | Should -Be 'Interrupted'
    }
    It 'does not report an older CLI run with only a summary as Succeeded' {
        $kit = New-Kit
        New-Item -ItemType Directory "$kit/output/partial" | Out-Null
        @{ Mode = 'Plan'; ReadOnly = $true } | ConvertTo-Json | Set-Content "$kit/output/partial/Assessment-Summary.json"
        (Get-RunList $kit | Where-Object id -EQ 'partial').status | Should -Be 'Incomplete'
        foreach ($f in 'Teams-Readiness-Status.csv', 'D365-Topology-Status.csv', 'Migration-Plan.json') { Set-Content "$kit/output/partial/$f" 'x' }
        (Get-RunList $kit | Where-Object id -EQ 'partial').status | Should -Be 'Succeeded'
    }
    It 'records Failed in run-status.json when a CLI run fails' {
        $cfgPath = Join-Path $TestDrive 'unsafe.json'
        $c = New-SafeConfig; $c.Migration.AllowExecution = $true
        $c | ConvertTo-Json -Depth 20 | Set-Content $cfgPath
        $out = Join-Path $TestDrive 'cli-fail'
        & (Get-Process -Id $PID).Path -NoProfile -File "$root/Invoke-MigrationAssessment.ps1" -ConfigPath $cfgPath -Mode Plan -OutputPath $out *> $null
        $LASTEXITCODE | Should -Not -Be 0
        $st = Get-Content "$out/run-status.json" -Raw | ConvertFrom-Json
        $st.Status | Should -Be 'Failed'
        $st.Error | Should -Match 'AllowExecution'
    }
}

Describe 'Assess vs Plan mode (Copilot review)' {
    BeforeEach {
        Mock -ModuleName AssessmentRunner Invoke-ACSContactCenterAssessment { [pscustomobject]@{ Reconciliation = @(); DomainReadiness = @(); Summary = [ordered]@{ DirectOffer = 0; DirectRouting = 0; Unknown = 0 } } }
        Mock -ModuleName AssessmentRunner Get-D365Topology { [pscustomobject]@{ Enabled = $false; Status = @() } }
        Mock -ModuleName AssessmentRunner Get-TeamsReadiness { [pscustomobject]@{ Datasets = @{}; Status = @(); RALicenseCapacity = $null } }
        Mock -ModuleName AssessmentRunner New-MigrationPlan { [pscustomobject]@{ ExecutionAllowed = $false; Waves = @() } }
    }
    It 'does not build a migration plan in Assess mode' {
        $r = Invoke-FullAssessment -Config (New-SafeConfig) -Mode Assess -OutputPath (Join-Path $TestDrive 'assess') -SkipConnect 6>$null
        Should -Invoke New-MigrationPlan -ModuleName AssessmentRunner -Times 0 -Exactly
        $r.Plan | Should -BeNullOrEmpty
    }
    It 'builds a migration plan in Plan mode' {
        $r = Invoke-FullAssessment -Config (New-SafeConfig) -Mode Plan -OutputPath (Join-Path $TestDrive 'plan') -SkipConnect 6>$null
        Should -Invoke New-MigrationPlan -ModuleName AssessmentRunner -Times 1 -Exactly
        $r.Plan | Should -Not -BeNullOrEmpty
    }
}

Describe 'License readiness' {
    BeforeAll {
        $script:pid_ = @{ Teams = 'p-teams'; Phone = 'p-phone'; RA = 'p-ra' }
        function New-Sku($Part, $Id, $Enabled, $Consumed, [string[]]$Plans, $Status = 'Enabled') {
            [pscustomobject]@{ SkuPartNumber = $Part; SkuId = $Id; CapabilityStatus = $Status; ConsumedUnits = $Consumed
                PrepaidUnits = [pscustomobject]@{ Enabled = $Enabled }
                ServicePlans = @($Plans | ForEach-Object { [pscustomobject]@{ ServicePlanName = $_; ServicePlanId = "id-$_" } }) }
        }
        function New-User($Id, [object[]]$Licenses, $Enabled = $true) {
            [pscustomobject]@{ Id = $Id; AccountEnabled = $Enabled; AssignedLicenses = @($Licenses) }
        }
        function New-Lic($SkuId, [string[]]$Disabled = @()) { [pscustomobject]@{ SkuId = $SkuId; DisabledPlans = @($Disabled) } }
        $script:skus = @(
            New-Sku 'SPE_E5' 'e5' 10 8 @('TEAMS1', 'MCOEV')
            New-Sku 'PHONESYSTEM_VIRTUALUSER' 'ra' 3 1 @('MCOEV_VIRTUALUSER')
            New-Sku 'MCOEV' 'old' 100 0 @('MCOEV') 'Suspended'
        )
    }

    It 'counts capacity only from enabled SKUs and keeps resource SKUs out of Phone System seats' {
        $c = New-LicenseCapacity $skus
        $c.PhonePurchased | Should -Be 10
        $c.PhoneFree | Should -Be 2
        $c.ResourcePurchased | Should -Be 3
        $c.ResourceFree | Should -Be 2
    }
    It 'handles a tenant with no Phone System or resource SKUs' {
        $c = New-LicenseCapacity @((New-Sku 'O365_BUSINESS' 'b' 5 5 @('EXCHANGE_S_STANDARD')))
        $c.PhoneFree | Should -Be 0
        $c.ResourceFree | Should -Be 0
    }
    It 'flags Phone System accounts whose Teams plan is disabled' {
        $inv = Get-LicenseInventory -Skus $skus -Users @(
            New-User 'u1' @(New-Lic 'e5')
            New-User 'u2' @(New-Lic 'e5' @('id-TEAMS1'))
        ) -SkipTeamsScan
        $r = New-LicenseReadinessResult -Inventory $inv
        $r.Summary.UniqueAccountsWithEnabledPhonePlan | Should -Be 2
        $r.Summary.PhoneAccountsWithoutRecognizedTeamsPlan | Should -Be 1
        ($r.Findings | Where-Object Area -EQ 'Teams entitlement').Status | Should -Be 'Manual validation required'
    }
    It 'flags matched resource accounts without a resource license and with sign-in enabled' {
        $inv = Get-LicenseInventory -Skus $skus -Users @(
            New-User 'ra1' @(New-Lic 'ra') $false
            New-User 'ra2' @() $true
        ) -ResourceAccounts @(
            [pscustomobject]@{ ObjectId = 'ra1'; UserPrincipalName = 'ra1@contoso.com' }
            [pscustomobject]@{ ObjectId = 'ra2'; UserPrincipalName = 'ra2@contoso.com' }
        )
        $r = New-LicenseReadinessResult -Inventory $inv
        $r.Summary.MatchedResourceInstancesMissingLicense | Should -Be 1
        $r.Summary.MatchedResourceInstancesWithSignInEnabled | Should -Be 1
        ($r.Findings | Where-Object Area -EQ 'Resource account validation').Status | Should -Be 'Additional licenses required'
        $r.Summary.OverallVerdict | Should -Be 'Additional licenses required'
    }
    It 'does not call an unmatched Teams instance unlicensed' {
        $inv = Get-LicenseInventory -Skus $skus -Users @() -ResourceAccounts @([pscustomobject]@{ ObjectId = 'nobody'; UserPrincipalName = 'x@contoso.com' })
        $r = New-LicenseReadinessResult -Inventory $inv
        $r.Summary.MatchedResourceInstancesMissingLicense | Should -Be 0
        @($r.Findings | Where-Object { $_.Area -eq 'Resource account validation' -and $_.Status -eq 'Manual validation required' }).Count | Should -BeGreaterThan 0
    }
    It 'derives new resource accounts from the migration plan, ignoring ones that already exist' {
        $inv = Get-LicenseInventory -Skus $skus -Users @() -ResourceAccounts @([pscustomobject]@{ ObjectId = 'a'; UserPrincipalName = 'ra_1@contoso.com' })
        $r = New-LicenseReadinessResult -Inventory $inv -PlannedResourceAccountUpns @('ra_1@contoso.com', 'ra_2@contoso.com', 'ra_3@contoso.com', 'ra_4@contoso.com')
        $r.Summary.AdditionalResourceAccountsSource | Should -Be 'MigrationPlan'
        $r.Summary.AdditionalResourceAccounts | Should -Be 3
        $r.Summary.AdditionalResourceSeats | Should -Be 1
    }
    It 'uses an explicit AdditionalResourceAccounts value over the plan' {
        $inv = Get-LicenseInventory -Skus $skus -SkipUserScan -SkipTeamsScan
        $r = New-LicenseReadinessResult -Inventory $inv -AdditionalResourceAccounts 1 -PlannedResourceAccountUpns @('a@x', 'b@x', 'c@x')
        $r.Summary.AdditionalResourceAccountsSource | Should -Be 'Config'
        $r.Summary.AdditionalResourceSeats | Should -Be 0
    }
    It 'reports manual validation, not capacity, when SKUs could not be read' {
        $inv = Get-LicenseInventory -SkusError 'Forbidden' -SkipUserScan -SkipTeamsScan
        $r = New-LicenseReadinessResult -Inventory $inv -AdditionalResourceAccounts 5
        $r.Summary.SkuScan | Should -Match 'Unavailable'
        @($r.Findings | Where-Object Status -EQ 'Additional licenses required').Count | Should -Be 0
        $r.Summary.OverallVerdict | Should -Be 'Manual validation required'
    }
    It 'follows Teams.Enabled and Licensing.Enabled' {
        $c = New-SafeConfig
        (Get-LicensingSettings $c).Enabled | Should -BeTrue
        $c.Teams.Enabled = $false; (Get-LicensingSettings $c).Enabled | Should -BeFalse
        $c.Teams.Enabled = $true; $c.Licensing.Enabled = $false; (Get-LicensingSettings $c).Enabled | Should -BeFalse
    }
    It 'does not need ACS details in Licensing mode' {
        $c = New-SafeConfig; $c.ACS.ConnectionString = 'endpoint=https://x/;accesskey=REPLACE_ME'
        @(Test-AssessmentConfigSafety $c -Mode Licensing).Count | Should -Be 0
        @(Test-AssessmentConfigSafety $c -Mode Plan).Count | Should -BeGreaterThan 0
    }
}

Describe 'Licensing in the migration plan and report' {
    BeforeAll {
        $script:out = Join-Path $TestDrive 'demo-lic'
        & (Get-Process -Id $PID).Path -NoProfile -File "$root/tools/New-DemoAssessment.ps1" -OutputPath $out | Out-Null
        $script:plan = Import-Csv "$out/Migration-Plan.csv"
        $script:report = Get-Content "$out/Readiness-Report.json" -Raw | ConvertFrom-Json
    }
    It 'gives free resource seats to rows in plan order and blocks the rest' {
        @($plan | Where-Object ResourceAccountLicense -EQ 'Seat available').Count | Should -Be 4
        @($plan | Where-Object ResourceAccountLicense -EQ 'Seat needed').Count | Should -Be 4
        ($plan | Select-Object -First 1).ResourceAccountLicense | Should -Be 'Seat available'
        ($plan | Where-Object ResourceAccountLicense -EQ 'Seat needed' | Select-Object -First 1).Blockers | Should -Match 'No free Teams Phone Resource Account license'
    }
    It 'writes licensing evidence and the consolidated report' {
        foreach ($f in 'License-SKU-Inventory.csv', 'License-Readiness-Findings.csv', 'License-Readiness-Summary.json', 'License-Readiness-Summary.csv', 'Readiness-Report.json', 'Readiness-Report.md') {
            Join-Path $out $f | Should -Exist
        }
        ($report.Sections | Where-Object Area -EQ 'Licensing').Status | Should -Be 'Action required'
        $report.OverallVerdict | Should -Be 'Action required'
        $report.ReadOnly | Should -BeTrue
        (Get-Content "$out/Migration-Plan.json" -Raw | ConvertFrom-Json).GlobalGates.LicenseReadiness | Should -Be 'Additional licenses required'
    }
    It 'takes the most severe section as the overall verdict' {
        $r = New-ReadinessReport -Config (New-SafeConfig) -Mode Licensing -License ([pscustomobject]@{
                Summary  = [ordered]@{ SkuScan = 'Complete'; OverallVerdict = 'Manual validation required'; PhoneSkuUnassignedSeats = 1; ResourceSkuUnassignedSeats = 1; AdditionalResourceAccounts = 0; AdditionalResourceAccountsSource = 'Config'; AdditionalResourceSeats = 0 }
                Findings = @() })
        $r.OverallVerdict | Should -Be 'Manual validation required'
        $r.Scenario | Should -Be 'Licensing only'
    }
}

Describe 'Licensing-only run' {
    BeforeAll {
        foreach ($cmd in 'Get-MgSubscribedSku', 'Get-MgUser', 'Get-CsOnlineApplicationInstance') {
            if (!(Get-Command $cmd -ErrorAction SilentlyContinue)) { New-Item "function:global:$cmd" -Value { } -Force | Out-Null }
        }
    }
    BeforeEach {
        Mock -ModuleName LicenseReadiness Import-Module { }
        Mock -ModuleName LicenseReadiness Get-Module { $true } -ParameterFilter { $ListAvailable }
        Mock -ModuleName LicenseReadiness Get-MgSubscribedSku { [pscustomobject]@{ SkuPartNumber = 'PHONESYSTEM_VIRTUALUSER'; SkuId = 'ra'; CapabilityStatus = 'Enabled'; ConsumedUnits = 0; PrepaidUnits = [pscustomobject]@{ Enabled = 5 }; ServicePlans = @() } }
        Mock -ModuleName LicenseReadiness Get-MgUser { }
        Mock -ModuleName LicenseReadiness Get-CsOnlineApplicationInstance { }
        Mock -ModuleName AssessmentRunner Invoke-ACSContactCenterAssessment { throw 'ACS must not be called in Licensing mode' }
    }
    It 'runs without ACS details and writes licensing evidence and the report' {
        $c = New-SafeConfig; $c.ACS = $null; $c.Licensing.AdditionalResourceAccounts = 2
        $o = Join-Path $TestDrive 'lic-only'
        $r = Invoke-FullAssessment -Config $c -Mode Licensing -OutputPath $o -SkipConnect 6>$null
        $r.License.Summary.ResourceSkuUnassignedSeats | Should -Be 5
        $r.License.Summary.AdditionalResourceSeats | Should -Be 0
        Should -Invoke Get-MgSubscribedSku -ModuleName LicenseReadiness -Times 1 -Exactly
        Should -Invoke Invoke-ACSContactCenterAssessment -ModuleName AssessmentRunner -Times 0 -Exactly
        Join-Path $o 'Readiness-Report.md' | Should -Exist
        Join-Path $o 'Migration-Plan.json' | Should -Not -Exist
    }
    It 'stops when subscribed SKUs cannot be read' {
        Mock -ModuleName LicenseReadiness Get-MgSubscribedSku { throw 'Forbidden' }
        $c = New-SafeConfig
        { Invoke-FullAssessment -Config $c -Mode Licensing -OutputPath (Join-Path $TestDrive 'lic-fail') -SkipConnect 6>$null } | Should -Throw '*subscribed SKUs*'
    }
    It 'standalone script requires a tenant' {
        { & "$root/Invoke-LicenseReadiness.ps1" -OutputDirectory (Join-Path $TestDrive 'x') } | Should -Throw '*TenantId*'
    }
}

Describe 'Incomplete evidence is not read as none (Copilot review, PR #2)' {
    BeforeAll {
        $script:sku = [pscustomobject]@{ SkuPartNumber = 'PHONESYSTEM_VIRTUALUSER'; SkuId = 'ra'; CapabilityStatus = 'Enabled'; ConsumedUnits = 0
            PrepaidUnits = [pscustomobject]@{ Enabled = 0 }; ServicePlans = @() }
    }
    It 'writes the licensing temp config without ACS and readable by the owner only' {
        $c = New-SafeConfig; $c.ACS.ConnectionString = 'endpoint=https://x/;accesskey=c2VjcmV0'
        $p = Join-Path $TestDrive 'lic.json'
        Write-LicensingConfigFile -Config $c -Path $p
        $text = Get-Content $p -Raw
        $text | Should -Not -Match 'c2VjcmV0'
        ($text | ConvertFrom-Json -AsHashtable).Contains('ACS') | Should -BeFalse
        ($text | ConvertFrom-Json).Licensing | Should -Not -BeNullOrEmpty
        if (!$IsWindows) { (Get-Item $p).UnixFileMode | Should -Be ([IO.UnixFileMode]'UserRead, UserWrite') }
        { Write-LicensingConfigFile -Config $c -Path $p } | Should -Throw   # never overwrites an existing file
    }
    It 'reports a SIP collection failure as manual validation, not "no trunks"' {
        $a = [pscustomobject]@{
            ACS = [pscustomobject]@{ SipError = '403 Forbidden' }; DomainReadiness = @(); Reconciliation = @()
            Summary = [ordered]@{ DirectOffer = 1; DirectRouting = 0; Unknown = 0 }
        }
        $r = New-ReadinessReport -Config (New-SafeConfig) -Mode Assess -Assessment $a
        $sec = $r.Sections | Where-Object Area -EQ 'Domains and SBCs'
        $sec.Status | Should -Be 'Manual validation required'
        $sec.Detail | Should -Match '403 Forbidden'
    }
    It 'draws no license conclusions from users or resource accounts when SKUs could not be read' {
        $inv = Get-LicenseInventory -SkusError 'Forbidden' -Users @(
            [pscustomobject]@{ Id = 'ra1'; AccountEnabled = $false; AssignedLicenses = @([pscustomobject]@{ SkuId = 'ra'; DisabledPlans = @() }) }
        ) -ResourceAccounts @([pscustomobject]@{ ObjectId = 'ra1'; UserPrincipalName = 'ra1@contoso.com' })
        $r = New-LicenseReadinessResult -Inventory $inv
        ($r.Findings | Where-Object Area -EQ 'Teams entitlement').Status | Should -Be 'Manual validation required'
        ($r.Findings | Where-Object Area -EQ 'Resource account validation').Status | Should -Be 'Manual validation required'
        $r.Summary.MatchedResourceInstancesMissingLicense | Should -BeNullOrEmpty
        @($r.Findings | Where-Object Status -EQ 'Additional licenses required').Count | Should -Be 0
    }
    It 'does not count planned accounts as new when Teams resource accounts were not checked' {
        $inv = Get-LicenseInventory -Skus @($sku) -SkipUserScan -SkipTeamsScan
        $r = New-LicenseReadinessResult -Inventory $inv -PlannedResourceAccountUpns @('ra_1@contoso.com', 'ra_2@contoso.com')
        $r.Summary.AdditionalResourceAccountsSource | Should -Be 'NotVerified'
        $r.Summary.AdditionalResourceAccounts | Should -BeNullOrEmpty
        $r.Summary.AdditionalResourceSeats | Should -BeNullOrEmpty
        ($r.Findings | Where-Object Area -EQ 'Incremental resource capacity').Status | Should -Be 'Manual validation required'
        # An explicit count still works without the Teams scan.
        $r2 = New-LicenseReadinessResult -Inventory $inv -AdditionalResourceAccounts 2 -PlannedResourceAccountUpns @('ra_1@contoso.com')
        $r2.Summary.AdditionalResourceSeats | Should -Be 2
    }
    It 'leaves capacity and gaps unknown when SKUs could not be read' {
        $inv = Get-LicenseInventory -SkusError 'Forbidden' -SkipUserScan -SkipTeamsScan
        $r = New-LicenseReadinessResult -Inventory $inv -AdditionalPhoneUsers 3 -AdditionalResourceAccounts 5
        foreach ($k in 'PhoneSkuPurchasedSeats', 'PhoneSkuUnassignedSeats', 'ResourceSkuPurchasedSeats', 'ResourceSkuUnassignedSeats', 'IndicativeAdditionalPhoneSeats', 'AdditionalResourceSeats') {
            $r.Summary[$k] | Should -BeNullOrEmpty -Because $k
        }
        $report = New-ReadinessReport -Config (New-SafeConfig) -Mode Licensing -License $r
        ($report.Sections | Where-Object Area -EQ 'Licensing').Detail | Should -Match 'capacity is unknown'
    }
    It 'blocks a plan row whose existing Resource Account license could not be verified' {
        $c = New-SafeConfig
        $upn = Get-TargetResourceAccountUpn '+12065550100' $c
        $teams = [pscustomobject]@{
            Datasets = @{ PhoneAssignments = [pscustomobject]@{ Records = @() }; ResourceAccounts = [pscustomobject]@{ Succeeded = $true; Records = @([pscustomobject]@{ UserPrincipalName = $upn; ObjectId = 'x' }) } }
            Status = @(); RALicenseCapacity = [pscustomobject]@{ SkuPresent = $true; Available = 1 }
        }
        $lic = [pscustomobject]@{
            Summary = [ordered]@{ SkuScan = 'Complete'; ResourceSkuUnassignedSeats = 1; OverallVerdict = 'Manual validation required' }
            ResourceAccounts = @([pscustomobject]@{ UserPrincipalName = $upn; ObjectId = 'x'; Matched = $false; Licensed = $null })
        }
        $recon = @([pscustomobject]@{ PhoneNumber = '+12065550100'; SourceModel = 'ACS Direct Offer'; TargetModel = 'Teams Calling Plan'; BlockingIssue = ''; D365Status = 'NotApplicable'; D365RecordId = $null })
        $plan = New-MigrationPlan -Config $c -D365Topology $null -TeamsReadiness $teams -Reconciliation $recon -DomainReadiness @() -LicenseReadiness $lic
        $row = $plan.Waves[0]
        $row.ResourceAccountLicense | Should -Be 'Not verified'
        $row.Ready | Should -BeFalse
        $row.Blockers | Should -Match 'Resource account license not verified'
    }
}

Describe 'Migration web workflow' {
    BeforeAll {
        function Complete-TestPreview {
            $id = Start-MigrationRun -Root $kit -Json $json -Mode Preview
            $dir = Join-Path $kit "output/$id"
            $st = Get-Content "$dir/run-status.json" -Raw | ConvertFrom-Json -AsHashtable
            $st.Status = 'Succeeded'
            $st | ConvertTo-Json | Set-Content "$dir/run-status.json"
            @{ RunMode = 'Preview'; Executed = $false; InputSha256 = $st.InputSha256 } |
                ConvertTo-Json | Set-Content "$dir/Teams-TPE-Provisioning-Audit.json"
            $id
        }
    }
    BeforeEach {
        $kit = Join-Path $TestDrive ([guid]::NewGuid().Guid)
        New-Item -ItemType Directory "$kit/config", "$kit/output", "$kit/schema", "$kit/templates" | Out-Null
        Copy-Item "$root/schema/tpe-provisioning-input.schema.json" "$kit/schema/"
        Copy-Item "$root/templates/tpe-provisioning-input*.json" "$kit/templates/"
        $spec = Get-Content "$root/templates/tpe-provisioning-input.acs-teams-only.sample.json" -Raw | ConvertFrom-Json -AsHashtable
        $spec.changeApproval.expiresAtUtc = [datetime]::UtcNow.AddDays(1).ToString('o')
        $json = $spec | ConvertTo-Json -Depth 20
        Mock Start-Process { } -ModuleName WebUI
    }
    It 'validates schema and shared business rules without starting a process' {
        { Test-MigrationInput $kit '{}' } | Should -Throw '*Invalid provisioning input*'
        $spec.resourceAccounts[0].applicationId = '99999999-9999-4999-8999-999999999999'
        { Test-MigrationInput $kit ($spec | ConvertTo-Json -Depth 20) } | Should -Throw '*ApplicationId mismatch*'
        Should -Invoke Start-Process -ModuleName WebUI -Times 0 -Exactly
    }
    It 'preserves exact input bytes and exposes migrations separately from assessments' {
        $id = Start-MigrationRun -Root $kit -Json $json -Mode Preview
        $path = "$kit/output/$id/tpe-provisioning-input.json"
        [IO.File]::ReadAllText($path) | Should -BeExactly $json
        $d = Get-RunDetail $kit $id
        $d.run.InputSha256 | Should -Be (Get-FileHash $path -Algorithm SHA256).Hash
        $d.run.Mode | Should -Be 'Preview'
        $overview = Get-MigrationOverview $kit
        $overview.runs.Count | Should -Be 1
        $overview.templates.Count | Should -Be 2
        Should -Invoke Start-Process -ModuleName WebUI -Times 1 -Exactly
    }
    It 'requires a successful preview before execution' {
        { Start-MigrationRun -Root $kit -Mode Execute -Confirmation "EXECUTE $($spec.tenantId)" } |
            Should -Throw '*successful preview and its exact input hash*'
        Should -Invoke Start-Process -ModuleName WebUI -Times 0 -Exactly
    }
    It 'requires successful preview audit evidence, not just a successful status' {
        $id = Complete-TestPreview
        Remove-Item "$kit/output/$id/Teams-TPE-Provisioning-Audit.json"
        { Start-MigrationRun -Root $kit -Mode Execute -PreviewId $id -ExpectedHash 'wrong' } |
            Should -Throw '*audit evidence*'
    }
    It 'rejects <PreviewStatus> <PreviewMode> evidence as execution approval' -ForEach @(
        @{ PreviewStatus = 'Succeeded'; PreviewMode = 'WhatIf' },
        @{ PreviewStatus = 'Failed'; PreviewMode = 'Preview' }
    ) {
        $id = Complete-TestPreview
        $statusPath = "$kit/output/$id/run-status.json"
        $st = Get-Content $statusPath -Raw | ConvertFrom-Json -AsHashtable
        $st.Status = $PreviewStatus
        $st.Mode = $PreviewMode
        $st | ConvertTo-Json | Set-Content $statusPath
        { Start-MigrationRun -Root $kit -Mode Execute -PreviewId $id -ExpectedHash $st.InputSha256 } |
            Should -Throw '*successful migration preview*'
    }
    It 'rejects changed preview input and a wrong confirmation' {
        $id = Complete-TestPreview
        $hash = (Get-RunDetail $kit $id).run.InputSha256
        { Start-MigrationRun -Root $kit -Mode Execute -PreviewId $id -ExpectedHash $hash -Confirmation 'yes' } |
            Should -Throw '*exact tenant ID*'
        Add-Content "$kit/output/$id/tpe-provisioning-input.json" ' '
        { Start-MigrationRun -Root $kit -Mode Execute -PreviewId $id -ExpectedHash $hash -Confirmation "EXECUTE $($spec.tenantId)" } |
            Should -Throw '*hash mismatch*'
    }
    It 'allows an expired approval date for <Mode> while keeping execution confirmation' -ForEach @(
        @{ Mode = 'WhatIf' }, @{ Mode = 'Execute' }
    ) {
        $spec.changeApproval.expiresAtUtc = '2020-01-01T00:00:00Z'
        $json = $spec | ConvertTo-Json -Depth 20
        if ($Mode -eq 'Execute') {
            $previewId = Complete-TestPreview
            $hash = (Get-RunDetail $kit $previewId).run.InputSha256
            { Start-MigrationRun -Root $kit -Mode Execute -PreviewId $previewId -ExpectedHash $hash -Confirmation 'yes' } |
                Should -Throw '*exact tenant ID*'
            $id = Start-MigrationRun -Root $kit -Mode Execute -PreviewId $previewId -ExpectedHash $hash -Confirmation "EXECUTE $($spec.tenantId)"
        }
        else { $id = Start-MigrationRun -Root $kit -Json $json -Mode WhatIf }
        (Get-RunDetail $kit $id).run.Mode | Should -Be $Mode
    }
    It 'executes only the saved preview and consumes it even when execution fails' {
        $id = Complete-TestPreview
        $hash = (Get-RunDetail $kit $id).run.InputSha256
        $exec = Start-MigrationRun -Root $kit -Mode Execute -PreviewId $id -ExpectedHash $hash `
            -Confirmation "EXECUTE $($spec.tenantId)" -Json '{"ignored":"never execute replacement input"}'
        [IO.File]::ReadAllText("$kit/output/$exec/tpe-provisioning-input.json") | Should -BeExactly $json
        $st = Get-Content "$kit/output/$exec/run-status.json" -Raw | ConvertFrom-Json -AsHashtable
        $st.Status = 'Failed'
        $st | ConvertTo-Json | Set-Content "$kit/output/$exec/run-status.json"
        { Start-MigrationRun -Root $kit -Mode Execute -PreviewId $id -ExpectedHash $hash -Confirmation "EXECUTE $($spec.tenantId)" } |
            Should -Throw '*already been used*'
    }
    It 'shares the assessment run lock and records process launch failures' {
        $id = Start-MigrationRun -Root $kit -Json $json -Mode WhatIf
        { Start-MigrationRun -Root $kit -Json $json -Mode Preview } | Should -Throw '*still running*'
        $st = Get-Content "$kit/output/$id/run-status.json" -Raw | ConvertFrom-Json -AsHashtable
        $st.Status = 'Succeeded'
        $st | ConvertTo-Json | Set-Content "$kit/output/$id/run-status.json"
        Mock Start-Process { throw 'launch failed' } -ModuleName WebUI
        { Start-MigrationRun -Root $kit -Json $json -Mode Preview } | Should -Throw '*launch failed*'
        $failed = @(Get-RunList $kit | Where-Object status -EQ 'Failed')
        $failed.Count | Should -Be 1
        (Get-RunDetail $kit $failed[0].id).run.Error | Should -Be 'launch failed'
    }
    It 'records a failed child process persistently without contacting any service' {
        New-Item -ItemType Directory "$kit/web" | Out-Null
        Copy-Item "$root/web/Start-MigrationRun.ps1" "$kit/web/"
        $id = Start-MigrationRun -Root $kit -Json $json -Mode Preview
        Add-Content "$kit/output/$id/tpe-provisioning-input.json" ' '
        & (Get-Process -Id $PID).Path -NoProfile -File "$kit/web/Start-MigrationRun.ps1" -OutputPath "$kit/output/$id" -Mode Preview 6>$null
        $LASTEXITCODE | Should -Be 1
        $d = Get-RunDetail $kit $id
        $d.run.Status | Should -Be 'Failed'
        $d.run.Error | Should -BeLike '*hash changed*'
        $d.run.CompletedAtUtc | Should -Not -BeNullOrEmpty
    }
    It 'passes <Mode> flags to the existing provisioning entry point and records completion' -ForEach @(
        @{ Mode = 'Preview' }, @{ Mode = 'WhatIf' }, @{ Mode = 'Execute' }
    ) {
        New-Item -ItemType Directory "$kit/web" | Out-Null
        Copy-Item "$root/web/Start-MigrationRun.ps1" "$kit/web/"
        @'
[CmdletBinding(SupportsShouldProcess)]
param([string]$InputPath, [switch]$Execute)
$mode = if (!$Execute) { 'Preview' } elseif ($WhatIfPreference) { 'WhatIf' } else { 'Execute' }
Set-Content (Join-Path (Split-Path $InputPath) 'observed-mode.txt') $mode -WhatIf:$false -Confirm:$false
'@ | Set-Content "$kit/Invoke-TeamsTpeProvisioning.ps1"
        $spec.eventGrid.deliveryMode = 'DirectWebhook'
        $json = $spec | ConvertTo-Json -Depth 20
        $id = Start-MigrationRun -Root $kit -Json $json -Mode Preview
        & (Get-Process -Id $PID).Path -NoProfile -File "$kit/web/Start-MigrationRun.ps1" -OutputPath "$kit/output/$id" -Mode $Mode 6>$null
        $LASTEXITCODE | Should -Be 0
        (Get-Content "$kit/output/$id/observed-mode.txt").Trim() | Should -Be $Mode
        (Get-RunDetail $kit $id).run.Status | Should -Be 'Succeeded'
    }
}

Describe 'Provisioning script' {
    BeforeAll {
        function New-TestInput([scriptblock]$Mutate) {
            $j = Get-Content "$root/templates/tpe-provisioning-input.acs-teams-only.sample.json" -Raw | ConvertFrom-Json -AsHashtable
            $j.changeApproval.expiresAtUtc = (Get-Date).ToUniversalTime().AddDays(1).ToString('o')
            $j.eventGrid.deliveryMode = 'DirectWebhook'
            if ($Mutate) { & $Mutate $j }
            $dir = Join-Path $TestDrive ([guid]::NewGuid().Guid)
            New-Item -ItemType Directory $dir | Out-Null
            $p = Join-Path $dir 'tpe-provisioning-input.json'
            $j | ConvertTo-Json -Depth 20 | Set-Content $p
            $p
        }
        $script:script = "$root/Invoke-TeamsTpeProvisioning.ps1"
    }
    AfterAll { Remove-Variable TpeTestState -Scope Global -ErrorAction SilentlyContinue }
    BeforeEach {
        # Mock every Teams call the script makes, so nothing reaches a tenant (and MicrosoftTeams need not be installed).
        $global:TpeTestState = @{ RA = $null; Number = $null; Policy = '' }
        foreach ($cmd in 'Connect-MicrosoftTeams', 'New-CsOnlineApplicationInstance', 'Set-CsOnlineApplicationInstance', 'Sync-CsOnlineApplicationInstance',
            'Set-CsPhoneNumberAssignment', 'Grant-CsOnlineVoiceRoutingPolicy', 'Get-CsOnlineApplicationInstance') {
            if (!(Get-Command $cmd -ErrorAction SilentlyContinue)) { New-Item "function:global:$cmd" -Value { } -Force | Out-Null }
        }
        Mock Import-Module { } -ParameterFilter { $Name -eq 'MicrosoftTeams' }
        Mock Import-Module { } -ParameterFilter { $Name -like '*TpeProvisioning.psm1' }
        Mock Import-Module { } -ParameterFilter { $Name -like '*TpeRollback.psm1' }
        Mock Connect-MicrosoftTeams { }
        Mock Get-CsOnlineApplicationInstance { if ($global:TpeTestState.RA) { $global:TpeTestState.RA } }
        Mock New-CsOnlineApplicationInstance {
            $global:TpeTestState.RA = [pscustomobject]@{
                ObjectId = [guid]::NewGuid().Guid; UserPrincipalName = $UserPrincipalName
                ApplicationId = [string]$ApplicationId; AcsResourceId = ''
            }
        }
        Mock Set-CsOnlineApplicationInstance {
            $global:TpeTestState.RA.ApplicationId = [string]$ApplicationId
            $global:TpeTestState.RA.AcsResourceId = [string]$AcsResourceId
        }
        Mock Sync-CsOnlineApplicationInstance { }
        Mock Set-CsPhoneNumberAssignment {
            $global:TpeTestState.Number = [pscustomobject]@{
                TelephoneNumber = $TelephoneNumber; NumberType = $NumberType
                AssignedPstnTargetId = $global:TpeTestState.RA.ObjectId; LocationId = ''; AssignmentCategory = 'Primary'
            }
        }
        Mock Grant-CsOnlineVoiceRoutingPolicy { $global:TpeTestState.Policy = $PolicyName }
        Mock Get-CsOnlineApplicationInstance { if ($global:TpeTestState.RA) { $global:TpeTestState.RA } } -ModuleName TpeRollback
        Mock Get-CsOnlineUser { [pscustomobject]@{ EnterpriseVoiceEnabled = [bool]$global:TpeTestState.Number } } -ModuleName TpeRollback
        Mock Get-CsPhoneNumberAssignment { if ($global:TpeTestState.Number) { $global:TpeTestState.Number } } -ModuleName TpeRollback
        Mock Get-CsUserPolicyAssignment {
            if ($global:TpeTestState.Policy) {
                [pscustomobject]@{ PolicySource = @([pscustomobject]@{ AssignmentType = 'Direct'; PolicyName = $global:TpeTestState.Policy; Reference = '' }) }
            }
        } -ModuleName TpeRollback
    }

    It 'accepts a valid approved input (input consistency checks can read the input)' {
        $p = New-TestInput
        { & $script -InputPath $p 6>$null 3>$null } | Should -Not -Throw
        Should -Invoke New-CsOnlineApplicationInstance -Times 0 -Exactly
        (Import-Csv (Join-Path (Split-Path $p) 'Teams-TPE-Provisioning-Result.csv')).RunMode | Should -Be 'Preview'
    }
    It 'does not block an expired approval date in <RunMode> mode' -ForEach @(
        @{ RunMode = 'Preview'; Execute = $false; Simulate = $false },
        @{ RunMode = 'WhatIf'; Execute = $true; Simulate = $true },
        @{ RunMode = 'Execute'; Execute = $true; Simulate = $false }
    ) {
        $p = New-TestInput { param($j) $j.changeApproval.expiresAtUtc = '2020-01-01T00:00:00Z' }
        & $script -InputPath $p -Execute:$Execute -WhatIf:$Simulate -Confirm:$false 6>$null 3>$null
        $audit = Get-Content (Join-Path (Split-Path $p) 'Teams-TPE-Provisioning-Audit.json') -Raw | ConvertFrom-Json
        $audit.RunMode | Should -Be $RunMode
        $audit.Executed | Should -Be ($Execute -and !$Simulate)
    }
    It 'rejects an application ID mismatch' {
        $p = New-TestInput { param($j) $j.resourceAccounts[0].applicationId = '99999999-9999-4999-8999-999999999999' }
        { & $script -InputPath $p 6>$null 3>$null } | Should -Throw '*ApplicationId mismatch*'
    }
    It 'records -Execute -WhatIf as not executed and makes no changes' {
        $p = New-TestInput
        & $script -InputPath $p -Execute -WhatIf 6>$null 3>$null
        Should -Invoke New-CsOnlineApplicationInstance -Times 0 -Exactly
        Should -Invoke Set-CsPhoneNumberAssignment -Times 0 -Exactly
        $row = Import-Csv (Join-Path (Split-Path $p) 'Teams-TPE-Provisioning-Result.csv')
        $row.Executed | Should -Be 'False'
        $row.RunMode | Should -Be 'WhatIf'
        $audit = Get-Content (Join-Path (Split-Path $p) 'Teams-TPE-Provisioning-Audit.json') -Raw | ConvertFrom-Json
        $audit.Executed | Should -BeFalse
        @($audit.Actions | Where-Object State -EQ 'Done').Count | Should -Be 0
    }
    It 'records real execution action by action' {
        $p = New-TestInput
        & $script -InputPath $p -Execute -Confirm:$false 6>$null 3>$null
        Should -Invoke New-CsOnlineApplicationInstance -Times 1 -Exactly
        Should -Invoke Set-CsPhoneNumberAssignment -Times 1 -Exactly
        Should -Invoke Grant-CsOnlineVoiceRoutingPolicy -Times 1 -Exactly
        $row = Import-Csv (Join-Path (Split-Path $p) 'Teams-TPE-Provisioning-Result.csv')
        $row.Executed | Should -Be 'True'
        $row.Actions | Should -Match 'Create TPE Resource Account: Done'
        $row.Actions | Should -Match 'Assign \+12065550100: Done'
    }
}
