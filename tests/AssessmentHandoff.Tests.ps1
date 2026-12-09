#requires -Version 7.2
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }

BeforeAll {
    $root = Split-Path $PSScriptRoot
    Import-Module (Join-Path $root 'src\TpeProvisioning.psm1') -Force
    Import-Module (Join-Path $root 'src\MigrationPlan.psm1') -Force
    Import-Module (Join-Path $root 'web\WebUI.psm1') -Force
}

Describe 'Assessment migration handoff' {
    BeforeEach {
        $kit = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $dir = Join-Path $kit 'output\assessment-one'
        $null = New-Item $dir, "$kit\templates", "$kit\config", "$kit\schema" -ItemType Directory -Force
        Copy-Item "$root\templates\tpe-provisioning-input*.json" "$kit\templates"
        Copy-Item "$root\schema\tpe-provisioning-input.schema.json" "$kit\schema"
        $cfg = Get-Content "$root\config\config.acs-teams-only.sample.json" -Raw | ConvertFrom-Json -AsHashtable
        $cfg.TenantId = '11111111-1111-4111-8111-111111111111'
        $cfg.Tpe.ApplicationId = '33333333-3333-4333-8333-333333333333'
        $cfg.ACS.ConnectionString = 'endpoint=https://saved.communication.azure.com/;accesskey=DO-NOT-EXPORT'
        $cfg | ConvertTo-Json -Depth 20 | Set-Content "$dir\config-used.json"
        @{ Status = 'Succeeded'; Mode = 'Plan'; StartedAtUtc = '2026-12-01T10:00:00Z'; ConfigName = 'customer.json'; Demo = $false } |
            ConvertTo-Json | Set-Content "$dir\run-status.json"
        @{ ReadOnly = $true; Mode = 'Plan'; D365Enabled = $false; AssessmentScenario = 'ACS-Teams-Only' } |
            ConvertTo-Json | Set-Content "$dir\Assessment-Summary.json"
        $plan = @{
            TenantId = $cfg.TenantId; PlanId = 'PLAN-SAVED'; Waves = @(
                @{ PhoneNumber = '+12065550100'; TargetModel = 'Teams Direct Routing'; TargetResourceAccountUPN = 'existing@contoso.com'; Blockers = 'Verify SBC'; ExistingTeamsAssignment = '' },
                @{ PhoneNumber = '+12065550200'; TargetModel = 'Teams Calling Plan'; TargetResourceAccountUPN = 'new@contoso.com'; Blockers = ''; ExistingTeamsAssignment = '' }
            )
        }
        $plan | ConvertTo-Json -Depth 10 | Set-Content "$dir\Migration-Plan.json"
        @(@{ Dataset = 'ResourceAccounts'; Succeeded = 'True' }) | Export-Csv "$dir\Teams-Readiness-Status.csv" -NoTypeInformation
        @(@{
            UserPrincipalName = 'existing@contoso.com'; ObjectId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
            DisplayName = 'Existing account'; ApplicationId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
        }) | ConvertTo-Json -AsArray | Set-Content "$dir\Teams-ResourceAccounts.json"
    }

    It 'maps saved plan and account evidence, never current settings or approval' {
        $cfg.TenantId = '22222222-2222-4222-8222-222222222222'
        $cfg | ConvertTo-Json -Depth 20 | Set-Content "$kit\config\customer.json"
        $import = New-MigrationDraftFromAssessment $kit assessment-one
        $draft = $import.input | ConvertFrom-Json
        $draft.tenantId | Should -Be '11111111-1111-4111-8111-111111111111'
        $draft.acs.endpoint | Should -Be 'https://saved.communication.azure.com/'
        $draft.application.applicationId | Should -Be '33333333-3333-4333-8333-333333333333'
        $draft.resourceAccounts.Count | Should -Be 2
        $draft.resourceAccounts[0].operation | Should -Be 'Reuse'
        $draft.resourceAccounts[0].objectId | Should -Be 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
        $draft.resourceAccounts[0].applicationId | Should -Be $draft.application.applicationId
        $draft.resourceAccounts[1].operation | Should -Be 'Create'
        $draft.resourceAccounts[1].phoneAssignment.phoneNumberType | Should -Be 'CallingPlan'
        $draft.resourceAccounts[0].phoneAssignment.assignmentMode | Should -Be 'ValidateOnly'
        $draft.resourceAccounts[0].license.assignmentMode | Should -Be 'ValidateOnly'
        $draft.changeApproval.planId | Should -Be 'PLAN-SAVED'
        $draft.changeApproval.status | Should -Be ''
        $draft.eventGrid.subscriptionMode | Should -Be 'ValidateExisting'
        $import.input | Should -Not -Match 'DO-NOT-EXPORT|accesskey|bbbbbbbb'
        $import.missingFields | Should -Contain 'changeApproval.status'
        $import.missingFields | Should -Contain 'application.displayName'
        $import.warnings -join ';' | Should -Match 'Verify SBC'
        { Test-MigrationInput $kit $import.input } | Should -Throw
    }

    It 'supports Assess-only evidence and D365 record mappings without inventing queue bindings' {
        Remove-Item "$dir\Migration-Plan.json"
        @{ ReadOnly = $true; Mode = 'Assess'; D365Enabled = $true; AssessmentScenario = 'ACS-D365-Teams' } |
            ConvertTo-Json | Set-Content "$dir\Assessment-Summary.json"
        $cfg.D365 = @{ Enabled = $true; EnvironmentUrl = 'https://saved.crm.dynamics.com' }
        $cfg | ConvertTo-Json -Depth 20 | Set-Content "$dir\config-used.json"
        @(@{ PhoneNumber = '+12065550300'; TargetModel = 'Teams Operator Connect'; D365RecordId = '55555555-5555-4555-8555-555555555555'; BlockingIssue = 'Number move pending' }) |
            Export-Csv "$dir\Number-Reconciliation.csv" -NoTypeInformation
        $import = New-MigrationDraftFromAssessment $kit assessment-one
        $draft = $import.input | ConvertFrom-Json
        $draft.workloadMode | Should -Be 'ACS-D365-Teams'
        $ra = $draft.resourceAccounts[0]
        $ra.userPrincipalName | Should -Be 'ra_12065550300@contoso.com'
        $ra.phoneAssignment.phoneNumberType | Should -Be 'OperatorConnect'
        $ra.d365Binding.environmentUrl | Should -Be 'https://saved.crm.dynamics.com'
        $ra.d365Binding.phoneNumberRecordId | Should -Be '55555555-5555-4555-8555-555555555555'
        $ra.d365Binding.queueId | Should -BeNullOrEmpty
        $ra.d365Binding.bindingMode | Should -Be 'ValidateOnly'
        $import.warnings -join ';' | Should -Match 'Number move pending'
    }

    It 'does not assume account absence when inventory is <Inventory>' -ForEach @(
        @{ Inventory = 'missing' }, @{ Inventory = 'failed' }, @{ Inventory = 'null' }
    ) {
        if ($Inventory -eq 'missing') { Remove-Item "$dir\Teams-ResourceAccounts.json" }
        elseif ($Inventory -eq 'failed') {
            @(@{ Dataset = 'ResourceAccounts'; Succeeded = 'False' }, @{ Dataset = 'PhoneAssignments'; Succeeded = 'True' }) |
                Export-Csv "$dir\Teams-Readiness-Status.csv" -NoTypeInformation
        }
        else { 'null' | Set-Content "$dir\Teams-ResourceAccounts.json" }
        $import = New-MigrationDraftFromAssessment $kit assessment-one
        $draft = $import.input | ConvertFrom-Json
        $draft.resourceAccounts[0].operation | Should -Be ''
        $draft.resourceAccounts[1].operation | Should -Be ''
        $import.warnings -join ';' | Should -Match 'inventory was not successfully collected'
        $import.missingFields | Should -Contain 'resourceAccounts[0].operation'
    }

    It 'distinguishes a successfully collected empty account inventory from a missing inventory' {
        '[]' | Set-Content "$dir\Teams-ResourceAccounts.json"
        $draft = (New-MigrationDraftFromAssessment $kit assessment-one).input | ConvertFrom-Json
        $draft.resourceAccounts[0].operation | Should -Be 'Create'
        $draft.resourceAccounts[1].operation | Should -Be 'Create'
    }

    It 'leaves missing historical configuration blank instead of loading current config or sample values' {
        Remove-Item "$dir\config-used.json"
        $cfg | ConvertTo-Json -Depth 20 | Set-Content "$kit\config\customer.json"
        $import = New-MigrationDraftFromAssessment $kit assessment-one
        $draft = $import.input | ConvertFrom-Json
        $draft.application.applicationId | Should -Be ''
        $draft.acs.endpoint | Should -Be ''
        $draft.resourceAccounts[0].phoneAssignment.voiceRoutingPolicy | Should -BeNullOrEmpty
        $import.input | Should -Not -Match 'DO-NOT-EXPORT|contoso.example.com'
        $import.warnings -join ';' | Should -Match 'current configuration is not substituted'
    }

    It 'rejects unsafe sources and excludes them from the selector: <Case>' -ForEach @(
        @{ Case = 'failed'; Status = 'Failed'; Demo = $false; Mode = 'Plan' },
        @{ Case = 'running'; Status = 'Running'; Demo = $false; Mode = 'Plan' },
        @{ Case = 'demo'; Status = 'Succeeded'; Demo = $true; Mode = 'Plan' },
        @{ Case = 'licensing'; Status = 'Succeeded'; Demo = $false; Mode = 'Licensing' }
    ) {
        @{ Status = $Status; Demo = $Demo; Mode = $Mode; Pid = $PID; StartedAtUtc = [datetime]::UtcNow.ToString('o') } |
            ConvertTo-Json | Set-Content "$dir\run-status.json"
        { New-MigrationDraftFromAssessment $kit assessment-one } | Should -Throw '*completed, non-demo*'
        (Get-MigrationOverview $kit).assessments.Count | Should -Be 0
    }

    It 'rejects tenant mismatches, duplicate numbers, and path traversal' {
        $plan.TenantId = '22222222-2222-4222-8222-222222222222'
        $plan | ConvertTo-Json -Depth 10 | Set-Content "$dir\Migration-Plan.json"
        { New-MigrationDraftFromAssessment $kit assessment-one } | Should -Throw '*conflicting tenant*'
        $plan.TenantId = $cfg.TenantId
        $plan.Waves[1].PhoneNumber = $plan.Waves[0].PhoneNumber
        $plan | ConvertTo-Json -Depth 10 | Set-Content "$dir\Migration-Plan.json"
        { New-MigrationDraftFromAssessment $kit assessment-one } | Should -Throw '*duplicate phone*'
        { New-MigrationDraftFromAssessment $kit '..' } | Should -Throw '*Invalid name*'
    }

    It 'lists completed assessments and refuses missing number evidence' {
        (Get-MigrationOverview $kit).assessments[0].id | Should -Be 'assessment-one'
        Remove-Item "$dir\Migration-Plan.json"
        { New-MigrationDraftFromAssessment $kit assessment-one } | Should -Throw '*no collected numbers*'
    }
}
