#requires -Version 7.2
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }

BeforeAll {
    $root = Split-Path $PSScriptRoot
    Import-Module (Join-Path $root 'src\TpeRollback.psm1') -Force
    Import-Module (Join-Path $root 'web\WebUI.psm1') -Force
    foreach ($cmd in 'Get-CsOnlineApplicationInstance', 'Get-CsOnlineUser', 'Get-CsPhoneNumberAssignment', 'Get-CsUserPolicyAssignment',
        'Set-CsOnlineApplicationInstance', 'Sync-CsOnlineApplicationInstance', 'Set-CsPhoneNumberAssignment',
        'Remove-CsPhoneNumberAssignment', 'Grant-CsOnlineVoiceRoutingPolicy') {
        if (!(Get-Command $cmd -ErrorAction SilentlyContinue)) { New-Item "function:global:$cmd" -Value {} -Force | Out-Null }
    }
    function Save-PolicyChange {
        $ctx = [ordered]@{ Target = 'ra@contoso.com'; ObjectId = $id; CreatedInRun = $false; PolicyName = 'NewPolicy' }
        Invoke-TpeRecordedChange $journal $path VoiceRoutingPolicy $ctx { $global:RollbackState.Policy = 'NewPolicy' } -VerificationSeconds 0
    }
    function Save-AssociationChange {
        $ctx = [ordered]@{
            Target = 'ra@contoso.com'; ObjectId = $id; CreatedInRun = $false
            ApplicationId = '33333333-3333-4333-8333-333333333333'; AcsResourceId = '44444444-4444-4444-8444-444444444444'
        }
        Invoke-TpeRecordedChange $journal $path Association $ctx {
            $global:RollbackState.RA.ApplicationId = $ctx.ApplicationId
            $global:RollbackState.RA.AcsResourceId = $ctx.AcsResourceId
        } -VerificationSeconds 0
    }
    function Save-NumberChange {
        $ctx = New-TpeNumberContext 'ra@contoso.com' $id '+12065550100' DirectRouting '' $false
        Invoke-TpeRecordedChange $journal $path NumberAssignment $ctx {
            foreach ($n in $global:RollbackState.Numbers.Values) {
                if ($n.AssignedPstnTargetId -eq $id) { $n.AssignedPstnTargetId = ''; $n.AssignmentCategory = '' }
            }
            $global:RollbackState.Numbers['+12065550100'].AssignedPstnTargetId = $id
            $global:RollbackState.Numbers['+12065550100'].AssignmentCategory = 'Primary'
            $global:RollbackState.Voice = $true
        } -VerificationSeconds 0
    }
}

Describe 'State-aware rollback' {
    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $null = New-Item $dir -ItemType Directory
        $path = Join-Path $dir 'Teams-TPE-Change-Journal.json'
        $resultPath = Join-Path $dir 'Rollback-Result.json'
        $id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
        $journal = New-TpeJournal '11111111-1111-4111-8111-111111111111' 'input-hash'
        $global:RollbackState = @{
            RA = [pscustomobject]@{
                ObjectId = $id; UserPrincipalName = 'ra@contoso.com'
                ApplicationId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'; AcsResourceId = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
            }

            Policy = ''; Voice = $false; Inherited = @()
            Numbers = @{
                '+12065550100' = [pscustomobject]@{
                    TelephoneNumber = '+12065550100'; NumberType = 'DirectRouting'; AssignedPstnTargetId = ''
                    LocationId = ''; AssignmentCategory = ''
                }
            }
        }
        Mock Get-CsOnlineApplicationInstance { $global:RollbackState.RA } -ModuleName TpeRollback
        Mock Get-CsOnlineUser { [pscustomobject]@{ EnterpriseVoiceEnabled = $global:RollbackState.Voice } } -ModuleName TpeRollback
        Mock Get-CsPhoneNumberAssignment {
            param($TelephoneNumber, $AssignedPstnTargetId)
            if ($TelephoneNumber) { $global:RollbackState.Numbers[$TelephoneNumber] }
            else { @($global:RollbackState.Numbers.Values | Where-Object AssignedPstnTargetId -EQ $AssignedPstnTargetId) }
        } -ModuleName TpeRollback
        Mock Get-CsUserPolicyAssignment {
            $sources = @($global:RollbackState.Inherited)
            if ($global:RollbackState.Policy) {
                $sources += [pscustomobject]@{
                    AssignmentType = 'Direct'; PolicyName = $global:RollbackState.Policy; Reference = ''
                }
            }
            if ($sources.Count) { [pscustomobject]@{ PolicySource = $sources } }
        } -ModuleName TpeRollback
        Mock Grant-CsOnlineVoiceRoutingPolicy { $global:RollbackState.Policy = [string]$PolicyName } -ModuleName TpeRollback
        Mock Set-CsOnlineApplicationInstance {
            $global:RollbackState.RA.ApplicationId = [string]$ApplicationId
            $global:RollbackState.RA.AcsResourceId = [string]$AcsResourceId
        } -ModuleName TpeRollback
        Mock Sync-CsOnlineApplicationInstance {} -ModuleName TpeRollback
        Mock Set-CsPhoneNumberAssignment {
            param($Identity, $TelephoneNumber, $NumberType, $LocationId, [Nullable[bool]]$EnterpriseVoiceEnabled)
            if ($null -ne $EnterpriseVoiceEnabled) { $global:RollbackState.Voice = [bool]$EnterpriseVoiceEnabled; return }
            $n = $global:RollbackState.Numbers[$TelephoneNumber]
            if ($Identity) {
                foreach ($old in $global:RollbackState.Numbers.Values) {
                    if ($old.AssignedPstnTargetId -eq $Identity) { $old.AssignedPstnTargetId = ''; $old.AssignmentCategory = '' }
                }
                $n.AssignedPstnTargetId = $Identity; $n.NumberType = $NumberType; $n.AssignmentCategory = 'Primary'
                $global:RollbackState.Voice = $true
            }
            if ($LocationId) { $n.LocationId = if ($LocationId -eq 'null') { '' } else { $LocationId } }
        } -ModuleName TpeRollback
        Mock Remove-CsPhoneNumberAssignment {
            $n = $global:RollbackState.Numbers[$TelephoneNumber]
            $n.AssignedPstnTargetId = ''; $n.AssignmentCategory = ''; $global:RollbackState.Voice = $false
        } -ModuleName TpeRollback
    }
    AfterAll { Remove-Variable RollbackState -Scope Global -ErrorAction SilentlyContinue }

    It 'persists Started and before-state before a write, and retains uncertainty after a timeout' {
        $ctx = [ordered]@{ Target = 'ra@contoso.com'; ObjectId = $id; CreatedInRun = $false; PolicyName = 'NewPolicy' }
        {
            Invoke-TpeRecordedChange $journal $path VoiceRoutingPolicy $ctx {
                $saved = Read-TpeJournal $path
                $saved.Entries[0].Status | Should -Be 'Started'
                $saved.Entries[0].Before.DirectPolicy | Should -Be ''
                $global:RollbackState.Policy = 'NewPolicy'
                throw 'service timeout after applying'
            }
        } | Should -Throw '*service timeout*'
        (Read-TpeJournal $path).Entries[0].Status | Should -Be 'Failed'
        $preview = Get-TpeRollbackPlan $path
        $preview.Entries[0].Status | Should -Be 'Ready'
        $r = Invoke-TpeRollback $path $preview $resultPath -Confirm:$false
        $r.Status | Should -Be 'Succeeded'
        $global:RollbackState.Policy | Should -Be ''
    }
    It 'does not write when state capture fails' {
        Mock Get-CsUserPolicyAssignment { throw 'permission denied' } -ModuleName TpeRollback
        { Save-PolicyChange } | Should -Throw '*permission denied*'
        $global:RollbackState.Policy | Should -Be ''
        Test-Path $path | Should -BeFalse
    }
    It 'treats a crash after a Started record as uncertain and reconciles live state' {
        Save-PolicyChange
        $j = Read-TpeJournal $path
        $j.Entries[0].Status = 'Started'; $j.Entries[0].After = $null
        Write-TpeDurableJson $path $j
        (Get-TpeRollbackPlan $path).Entries[0].Status | Should -Be 'Ready'
        $global:RollbackState.Policy = ''
        (Get-TpeRollbackPlan $path).Entries[0].Status | Should -Be 'AlreadyRestored'
    }
    It 'previews without tenant writes and blocks drift introduced after preview' {
        Save-PolicyChange
        $preview = Get-TpeRollbackPlan $path
        Should -Invoke Grant-CsOnlineVoiceRoutingPolicy -ModuleName TpeRollback -Times 0 -Exactly
        $global:RollbackState.Policy = 'AnotherAdminPolicy'
        $r = Invoke-TpeRollback $path $preview $resultPath -Confirm:$false
        $r.Status | Should -Be 'NeedsAttention'
        $r.Entries[0].Outcome | Should -Be 'Conflict'
        $global:RollbackState.Policy | Should -Be 'AnotherAdminPolicy'
        Should -Invoke Grant-CsOnlineVoiceRoutingPolicy -ModuleName TpeRollback -Times 0 -Exactly
    }
    It 'restores in dependency order, synchronizes associations, and skips verified restorations on retry' {
        Save-AssociationChange; Save-NumberChange; Save-PolicyChange
        $preview = Get-TpeRollbackPlan $path
        $r = Invoke-TpeRollback $path $preview $resultPath -Confirm:$false
        $r.Status | Should -Be 'Succeeded'
        @($r.Entries | ForEach-Object Type) | Should -Be @('VoiceRoutingPolicy', 'NumberAssignment', 'Association')
        $global:RollbackState.RA.AcsResourceId | Should -Be 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
        $global:RollbackState.Numbers['+12065550100'].AssignedPstnTargetId | Should -Be ''
        $global:RollbackState.Voice | Should -BeFalse
        Should -Invoke Sync-CsOnlineApplicationInstance -ModuleName TpeRollback -Times 1 -Exactly
        $retry = Invoke-TpeRollback $path (Get-TpeRollbackPlan $path) $resultPath -Confirm:$false
        @($retry.Entries | Where-Object Outcome -NE 'AlreadyRestored').Count | Should -Be 0
        Should -Invoke Sync-CsOnlineApplicationInstance -ModuleName TpeRollback -Times 1 -Exactly
    }
    It 'resumes association synchronization after the restore write succeeded but sync failed' {
        Save-AssociationChange
        Mock Sync-CsOnlineApplicationInstance { throw 'sync timeout' } -ModuleName TpeRollback
        $r = Invoke-TpeRollback $path (Get-TpeRollbackPlan $path) $resultPath -Confirm:$false 3>$null
        $r.Status | Should -Be 'NeedsAttention'
        $global:RollbackState.RA.ApplicationId | Should -Be 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
        $preview = Get-TpeRollbackPlan $path
        $preview.Entries[0].Status | Should -Be 'Ready'
        Mock Sync-CsOnlineApplicationInstance {} -ModuleName TpeRollback
        $retry = Invoke-TpeRollback $path $preview $resultPath -Confirm:$false
        $retry.Status | Should -Be 'Succeeded'
        Should -Invoke Set-CsOnlineApplicationInstance -ModuleName TpeRollback -Times 1 -Exactly
    }
    It 'restores a previous number and its emergency location after an interrupted inverse' {
        $global:RollbackState.Voice = $true
        $global:RollbackState.Numbers['+12065550200'] = [pscustomobject]@{
            TelephoneNumber = '+12065550200'; NumberType = 'DirectRouting'; AssignedPstnTargetId = $id
            LocationId = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'; AssignmentCategory = 'Primary'
        }
        Save-NumberChange
        Mock Set-CsPhoneNumberAssignment { throw 'assignment service unavailable' } -ModuleName TpeRollback
        $r = Invoke-TpeRollback $path (Get-TpeRollbackPlan $path) $resultPath -Confirm:$false 3>$null
        $r.Status | Should -Be 'NeedsAttention'
        $preview = Get-TpeRollbackPlan $path
        $preview.Entries[0].Status | Should -Be 'Ready'
        $preview.Entries[0].Reason | Should -Match 'checkpoint'
        Mock Set-CsPhoneNumberAssignment {
            $n = $global:RollbackState.Numbers[$TelephoneNumber]
            $n.AssignedPstnTargetId = $Identity; $n.AssignmentCategory = 'Primary'
            $n.LocationId = $LocationId; $global:RollbackState.Voice = $true
        } -ModuleName TpeRollback
        $retry = Invoke-TpeRollback $path $preview $resultPath -Confirm:$false
        $retry.Status | Should -Be 'Succeeded'
        $global:RollbackState.Numbers['+12065550200'].AssignedPstnTargetId | Should -Be $id
        $global:RollbackState.Numbers['+12065550200'].LocationId | Should -Be 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'
        Should -Invoke Remove-CsPhoneNumberAssignment -ModuleName TpeRollback -Times 1 -Exactly
    }
    It 'does not steal a previous number that has been reassigned to somebody else' {
        $global:RollbackState.Numbers['+12065550200'] = [pscustomobject]@{
            TelephoneNumber = '+12065550200'; NumberType = 'DirectRouting'; AssignedPstnTargetId = $id
            LocationId = ''; AssignmentCategory = 'Primary'
        }
        Save-NumberChange
        $global:RollbackState.Numbers['+12065550200'].AssignedPstnTargetId = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
        (Get-TpeRollbackPlan $path).Entries[0].Status | Should -Be 'Conflict'
    }
    It 'blocks earlier account operations when a later restoration conflicts' {
        Save-AssociationChange; Save-PolicyChange
        $global:RollbackState.Policy = 'ExternalChange'
        $r = Invoke-TpeRollback $path (Get-TpeRollbackPlan $path) $resultPath -Confirm:$false
        $r.Entries[1].Outcome | Should -Be 'Blocked'
        Should -Invoke Set-CsOnlineApplicationInstance -ModuleName TpeRollback -Times 0 -Exactly
    }
    It 'keeps new accounts and unsupported association clearing manual' {
        $global:RollbackState.RA.AcsResourceId = ''
        Save-AssociationChange
        (Get-TpeRollbackPlan $path).Entries[0].Status | Should -Be 'Manual'
        $j = Read-TpeJournal $path
        $j.Entries[0].Context.CreatedInRun = $true
        Write-TpeDurableJson $path $j
        (Get-TpeRollbackPlan $path).Entries[0].Reason | Should -Match 'created by this run'
    }
    It 'rejects changed source evidence and mismatched account identity' {
        Save-PolicyChange
        $preview = Get-TpeRollbackPlan $path
        Add-Content $path ' '
        { Invoke-TpeRollback $path $preview $resultPath -Confirm:$false } | Should -Throw '*no longer matches*'
        $j = Read-TpeJournal $path
        $j.Entries[0].Context.ObjectId = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
        Write-TpeDurableJson $path $j
        { Read-TpeJournal $path } | Should -Throw '*identity*'
    }
    It 'does not execute a step that was not eligible in the reviewed preview' {
        Save-PolicyChange
        $global:RollbackState.Policy = 'ExternalChange'
        $preview = Get-TpeRollbackPlan $path
        $global:RollbackState.Policy = 'NewPolicy'
        $r = Invoke-TpeRollback $path $preview $resultPath -Confirm:$false
        $r.Entries[0].Outcome | Should -Be 'Conflict'
        Should -Invoke Grant-CsOnlineVoiceRoutingPolicy -ModuleName TpeRollback -Times 0 -Exactly
    }
    It 'removes a new direct policy without replacing inheritance and blocks inherited drift' {
        $global:RollbackState.Inherited = @([pscustomobject]@{
            AssignmentType = 'Group'; PolicyName = 'GroupPolicy'; Reference = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'
        })
        Save-PolicyChange
        $r = Invoke-TpeRollback $path (Get-TpeRollbackPlan $path) $resultPath -Confirm:$false
        $r.Status | Should -Be 'Succeeded'
        $global:RollbackState.Policy | Should -Be ''
        $global:RollbackState.Inherited[0].PolicyName | Should -Be 'GroupPolicy'
        $global:RollbackState.Policy = 'NewPolicy'
        $global:RollbackState.Inherited[0].PolicyName = 'ChangedGroupPolicy'
        (Get-TpeRollbackPlan $path).Entries[0].Status | Should -Be 'Conflict'
    }
    It 'restores an enabled voice flag when the original account had no assigned number' {
        $global:RollbackState.Voice = $true
        Save-NumberChange
        $r = Invoke-TpeRollback $path (Get-TpeRollbackPlan $path) $resultPath -Confirm:$false
        $r.Status | Should -Be 'Succeeded'
        $global:RollbackState.Voice | Should -BeTrue
        $global:RollbackState.Numbers['+12065550100'].AssignedPstnTargetId | Should -Be ''
    }
    It 'uses the real CLI entry point to persist a preview, reject changed approval and restore under file locks' {
        Save-PolicyChange
        Mock Import-Module {} -ParameterFilter { $Name -eq 'MicrosoftTeams' -or $Name -like '*TpeRollback.psm1' }
        Mock Connect-MicrosoftTeams {}
        $cli = Join-Path $root 'Invoke-TeamsTpeRollback.ps1'
        $review = Join-Path $dir 'review'
        $null = & $cli -JournalPath $path -OutputPath $review 6>$null
        $previewPath = Join-Path $review 'Rollback-Preview.json'
        $hash = (Get-FileHash $previewPath -Algorithm SHA256).Hash
        $attempt = Join-Path $dir 'attempt'
        { & $cli -JournalPath $path -PreviewPath $previewPath -OutputPath $attempt -Execute -Confirm:$false } |
            Should -Throw '*ExpectedPreviewHash*'
        { & $cli -JournalPath $path -PreviewPath $previewPath -ExpectedPreviewHash wrong -OutputPath $attempt -Execute -Confirm:$false } |
            Should -Throw '*hash changed*'
        $r = & $cli -JournalPath $path -PreviewPath $previewPath -ExpectedPreviewHash $hash -OutputPath $attempt -Execute -Confirm:$false
        $r.Status | Should -Be 'Succeeded'
        (Get-Content (Join-Path $attempt 'Rollback-Result.json') -Raw | ConvertFrom-Json).Status | Should -Be 'Succeeded'
        $global:RollbackState.Policy | Should -Be ''
    }
    It 'reconciles persisted state independently of JSON property order' {
        Save-PolicyChange
        $j = Read-TpeJournal $path
        $entry = $j.Entries[0]
        $entry.Before = [ordered]@{ Inherited = @(); DirectPolicy = ''; ObjectId = $id }
        $entry.Desired = [ordered]@{ Inherited = @(); DirectPolicy = 'NewPolicy'; ObjectId = $id }
        Write-TpeDurableJson $path $j
        $preview = Get-TpeRollbackPlan $path
        $preview.Entries[0].Status | Should -Be 'Ready'
        (Invoke-TpeRollback $path $preview $resultPath -Confirm:$false).Status | Should -Be 'Succeeded'
    }
    It 'refuses a forward number transfer instead of changing an uncaptured owner account' {
        $other = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'
        $global:RollbackState.Numbers['+12065550100'].AssignedPstnTargetId = $other
        $global:RollbackState.Numbers['+12065550100'].AssignmentCategory = 'Primary'
        { Save-NumberChange } | Should -Throw '*already assigned to another Teams target*'
        $global:RollbackState.Numbers['+12065550100'].AssignedPstnTargetId | Should -Be $other
        Test-Path $path | Should -BeFalse
    }
    It 'honors WhatIf without writing a rollback journal or changing Teams' {
        Save-PolicyChange
        $r = Invoke-TpeRollback $path (Get-TpeRollbackPlan $path) $resultPath -WhatIf
        $r.Entries[0].Outcome | Should -Be 'WhatIf'
        Test-Path (Join-Path $dir 'Teams-TPE-Rollback-Journal.json') | Should -BeFalse
        Should -Invoke Grant-CsOnlineVoiceRoutingPolicy -ModuleName TpeRollback -Times 0 -Exactly
    }
}
