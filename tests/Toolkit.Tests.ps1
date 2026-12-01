#requires -Version 7.2
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
# Offline tests: no tenant, no network. Run with: Invoke-Pester ./tests

BeforeAll {
    $script:root = Split-Path -Parent $PSScriptRoot
    foreach ($m in 'MigrationToolkit', 'D365Topology', 'TeamsReadiness', 'MigrationPlan', 'AssessmentRunner') {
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
    It 'refuses to overwrite samples or provisioning input' {
        { New-ConfigFromTemplate $root 'tpe-provisioning-input' 'config.sample.json' } | Should -Throw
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
        $global:TpeTestState = @{ RA = $null }
        foreach ($cmd in 'Connect-MicrosoftTeams', 'New-CsOnlineApplicationInstance', 'Set-CsOnlineApplicationInstance', 'Sync-CsOnlineApplicationInstance',
            'Set-CsPhoneNumberAssignment', 'Grant-CsOnlineVoiceRoutingPolicy', 'Get-CsOnlineApplicationInstance') {
            if (!(Get-Command $cmd -ErrorAction SilentlyContinue)) { New-Item "function:global:$cmd" -Value { } -Force | Out-Null }
        }
        Mock Import-Module { } -ParameterFilter { $Name -eq 'MicrosoftTeams' }
        Mock Connect-MicrosoftTeams { }
        Mock Get-CsOnlineApplicationInstance { $global:TpeTestState.RA }
        Mock New-CsOnlineApplicationInstance { $global:TpeTestState.RA = [pscustomobject]@{ ObjectId = [guid]::NewGuid().Guid } }
        Mock Set-CsOnlineApplicationInstance { }
        Mock Sync-CsOnlineApplicationInstance { }
        Mock Set-CsPhoneNumberAssignment { }
        Mock Grant-CsOnlineVoiceRoutingPolicy { }
    }

    It 'accepts a valid approved input (input consistency checks can read the input)' {
        $p = New-TestInput
        { & $script -InputPath $p 6>$null 3>$null } | Should -Not -Throw
        Should -Invoke New-CsOnlineApplicationInstance -Times 0 -Exactly
        (Import-Csv (Join-Path (Split-Path $p) 'Teams-TPE-Provisioning-Result.csv')).RunMode | Should -Be 'Preview'
    }
    It 'rejects an expired approval' {
        $p = New-TestInput { param($j) $j.changeApproval.expiresAtUtc = '2020-01-01T00:00:00Z' }
        { & $script -InputPath $p 6>$null 3>$null } | Should -Throw '*expired*'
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
