Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-TpeDurableJson {
    param([string]$Path, [System.Collections.IDictionary]$Value)
    $temp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($Value | ConvertTo-Json -Depth 40))
        $stream = [IO.FileStream]::new($temp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush($true) }
        finally { $stream.Dispose() }
        [IO.File]::Move($temp, $Path, $true)
    }
    finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}

function Get-TpeProperty {
    param($Object, [string]$Name)
    if ($Object -is [Collections.IDictionary] -and $Object.Contains($Name)) { return $Object[$Name] }
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    throw "Cannot safely capture state: required property '$Name' was not returned."
}

function ConvertTo-TpeId($Value) {
    if (!$Value -or [string]$Value -eq [guid]::Empty.ToString()) { return '' }
    ([string]$Value).ToLowerInvariant()
}

function Copy-TpeState($State) { $State | ConvertTo-Json -Depth 30 | ConvertFrom-Json -AsHashtable }

function Test-TpeStateEqual($Left, $Right) {
    if ($null -eq $Left -or $null -eq $Right) { return $null -eq $Left -and $null -eq $Right }
    # PowerShell 7.2 deserializes unordered hashtables, so JSON key order is not state.
    if ($Left -is [Collections.IDictionary] -or $Right -is [Collections.IDictionary]) {
        if ($Left -isnot [Collections.IDictionary] -or $Right -isnot [Collections.IDictionary] -or $Left.Count -ne $Right.Count) { return $false }
        foreach ($key in $Left.Keys) {
            if (!$Right.Contains($key) -or !(Test-TpeStateEqual $Left[$key] $Right[$key])) { return $false }
        }
        return $true
    }
    if ($Left -is [Collections.IList] -or $Right -is [Collections.IList]) {
        if ($Left -isnot [Collections.IList] -or $Right -isnot [Collections.IList] -or $Left.Count -ne $Right.Count) { return $false }
        for ($i = 0; $i -lt $Left.Count; $i++) { if (!(Test-TpeStateEqual $Left[$i] $Right[$i])) { return $false } }
        return $true
    }
    $Left.GetType() -eq $Right.GetType() -and $Left -ceq $Right
}

function Get-TpeAccount {
    param([System.Collections.IDictionary]$Context)
    $ra = Get-CsOnlineApplicationInstance -Identity $Context.ObjectId -ErrorAction Stop
    if (!$ra -or (ConvertTo-TpeId (Get-TpeProperty $ra ObjectId)) -ne $Context.ObjectId) {
        throw "Resource Account identity changed or is unavailable: $($Context.Target)."
    }
    $ra
}

function ConvertTo-TpeNumberState {
    param($Row, [string]$Number, [string]$NumberType)
    if (!$Row) {
        if ($NumberType -ne 'DirectRouting') { throw "Number inventory is unavailable for $Number ($NumberType)." }
        return [ordered]@{ Number = $Number; NumberType = $NumberType; OwnerId = ''; LocationId = ''; Category = '' }
    }
    $owner = ConvertTo-TpeId (Get-TpeProperty $Row AssignedPstnTargetId)
    $category = [string](Get-TpeProperty $Row AssignmentCategory)
    [ordered]@{
        Number = [string](Get-TpeProperty $Row TelephoneNumber)
        NumberType = [string](Get-TpeProperty $Row NumberType)
        OwnerId = $owner
        LocationId = ConvertTo-TpeId (Get-TpeProperty $Row LocationId)
        Category = if ($owner) { $category } else { '' }
    }
}

function Get-TpeAssignedNumbers {
    param([string]$ObjectId)
    $rows = @(Get-CsPhoneNumberAssignment -AssignedPstnTargetId $ObjectId -Top 1000 -ErrorAction Stop)
    if ($rows.Count -ge 1000) { throw 'Number inventory was truncated; capture cannot be trusted.' }
    @($rows | ForEach-Object { ConvertTo-TpeNumberState $_ '' '' } | Sort-Object Number)
}

function New-TpeNumberContext {
    param([string]$Target, [string]$ObjectId, [string]$Number, [string]$NumberType, [string]$LocationId, [bool]$CreatedInRun)
    $scope = @(@(Get-TpeAssignedNumbers $ObjectId) | ForEach-Object { [ordered]@{ Number = $_.Number; NumberType = $_.NumberType } })
    if ($Number -notin @($scope | ForEach-Object Number)) { $scope += [ordered]@{ Number = $Number; NumberType = $NumberType } }
    [ordered]@{
        Target = $Target; ObjectId = $ObjectId; CreatedInRun = $CreatedInRun
        Number = $Number; NumberType = $NumberType; LocationId = (ConvertTo-TpeId $LocationId)
        Numbers = @($scope | Sort-Object Number)
    }
}

function Get-TpeOperationState {
    param([string]$Type, [System.Collections.IDictionary]$Context)
    if ($Type -eq 'CreateResourceAccount') {
        # A successful complete query distinguishes absence from permission/service errors.
        $rows = @(Get-CsOnlineApplicationInstance -ErrorAction Stop |
            Where-Object { (Get-TpeProperty $_ UserPrincipalName) -eq $Context.Target })
        if ($rows.Count -gt 1) { throw "Ambiguous Resource Account identity: $($Context.Target)." }
        return [ordered]@{
            Exists = [bool]$rows.Count
            ObjectId = if ($rows.Count) { ConvertTo-TpeId (Get-TpeProperty $rows[0] ObjectId) } else { '' }
        }
    }
    if ($Type -eq 'CreateEventGridSubscription') {
        $rows = @(Get-AzEventGridSubscription -SourceResourceId $Context.ResourceId -ErrorAction Stop |
            Where-Object { (Get-TpeProperty $_ EventSubscriptionName) -eq $Context.SubscriptionName })
        return [ordered]@{ Exists = [bool]$rows.Count; ResourceId = $Context.ResourceId; SubscriptionName = $Context.SubscriptionName }
    }
    $ra = Get-TpeAccount $Context
    if ($Type -in @('Association', 'Synchronize')) {
        return [ordered]@{
            ObjectId = $Context.ObjectId
            ApplicationId = ConvertTo-TpeId (Get-TpeProperty $ra ApplicationId)
            AcsResourceId = ConvertTo-TpeId (Get-TpeProperty $ra AcsResourceId)
        }
    }
    if ($Type -eq 'VoiceRoutingPolicy') {
        $policies = @(Get-CsUserPolicyAssignment -Identity $Context.ObjectId -PolicyType OnlineVoiceRoutingPolicy -ErrorAction Stop)
        $sources = @($policies | ForEach-Object { @(Get-TpeProperty $_ PolicySource) } | ForEach-Object {
            [ordered]@{
                AssignmentType = [string](Get-TpeProperty $_ AssignmentType)
                PolicyName = ([string](Get-TpeProperty $_ PolicyName) -replace '^Tag:', '')
                Reference = [string](Get-TpeProperty $_ Reference)
            }
        } | Sort-Object AssignmentType, PolicyName, Reference)
        $direct = @($sources | Where-Object AssignmentType -EQ 'Direct')
        if ($direct.Count -gt 1) { throw 'Ambiguous direct voice routing policy assignment.' }
        return [ordered]@{
            ObjectId = $Context.ObjectId
            DirectPolicy = if ($direct.Count) { $direct[0].PolicyName } else { '' }
            Inherited = @($sources | Where-Object AssignmentType -NE 'Direct')
        }
    }
    if ($Type -eq 'NumberAssignment') {
        $user = Get-CsOnlineUser -Identity $Context.ObjectId -ErrorAction Stop
        $voice = Get-TpeProperty $user EnterpriseVoiceEnabled
        if ($voice -isnot [bool]) { throw 'EnterpriseVoiceEnabled was not returned as a Boolean.' }
        $numbers = @($Context.Numbers | ForEach-Object {
            $item = $_
            $rows = @(Get-CsPhoneNumberAssignment -TelephoneNumber $item.Number -Top 2 -ErrorAction Stop)
            if ($rows.Count -gt 1) { throw "Ambiguous number inventory: $($item.Number)." }
            ConvertTo-TpeNumberState $(if ($rows.Count) { $rows[0] } else { $null }) $item.Number $item.NumberType
        })
        return [ordered]@{
            ObjectId = $Context.ObjectId; EnterpriseVoiceEnabled = $voice
            Assignments = @(Get-TpeAssignedNumbers $Context.ObjectId); Numbers = $numbers
        }
    }
    throw "Unsupported journal operation: $Type"
}

function Get-TpeDesiredState {
    param([string]$Type, [System.Collections.IDictionary]$Context, $Before)
    $desired = Copy-TpeState $Before
    switch ($Type) {
        { $_ -in 'CreateResourceAccount', 'CreateEventGridSubscription' } { $desired.Exists = $true }
        'Association' { $desired.ApplicationId = ConvertTo-TpeId $Context.ApplicationId; $desired.AcsResourceId = ConvertTo-TpeId $Context.AcsResourceId }
        'VoiceRoutingPolicy' { $desired.DirectPolicy = $Context.PolicyName -replace '^Tag:', '' }
        'NumberAssignment' {
            if (@($Before.Assignments).Count -gt 1 -or @($Before.Assignments | Where-Object Category -NE 'Primary').Count) {
                throw 'Multiple/alternate number assignments require an approved separate workflow; no number write was attempted.'
            }
            $requested = @($Before.Numbers | Where-Object Number -EQ $Context.Number)[0]
            if ($requested.OwnerId -and $requested.OwnerId -ne $Context.ObjectId) {
                throw 'Requested number is already assigned to another Teams target. Complete the approved separate number-move workflow first.'
            }
            foreach ($n in $desired.Numbers) {
                if ($n.OwnerId -eq $Context.ObjectId) { $n.OwnerId = ''; $n.Category = '' }
                if ($n.Number -eq $Context.Number) {
                    $n.NumberType = $Context.NumberType; $n.OwnerId = $Context.ObjectId; $n.Category = 'Primary'
                    if ($Context.LocationId) { $n.LocationId = $Context.LocationId }
                }
            }
            $desired.EnterpriseVoiceEnabled = $true
            $desired.Assignments = @($desired.Numbers | Where-Object OwnerId -EQ $Context.ObjectId)
        }
    }
    $desired
}

function New-TpeJournal {
    param([string]$TenantId, [string]$InputSha256)
    [ordered]@{
        SchemaVersion = '1.0'; JournalId = [guid]::NewGuid().ToString()
        TenantId = (ConvertTo-TpeId $TenantId); InputSha256 = $InputSha256
        CreatedAtUtc = [datetime]::UtcNow.ToString('o'); Entries = @()
    }
}

function Invoke-TpeRecordedChange {
    param(
        [System.Collections.IDictionary]$Journal, [string]$Path, [string]$Type,
        [System.Collections.IDictionary]$Context, [scriptblock]$Do,
        $Desired, [string]$SourceEntryId, [int]$VerificationSeconds = 120, $ExpectedBefore
    )
    $before = Get-TpeOperationState $Type $Context
    if ($PSBoundParameters.ContainsKey('ExpectedBefore') -and !(Test-TpeStateEqual $before $ExpectedBefore)) {
        throw "Live state changed immediately before $Type. No overwrite is allowed."
    }
    if ($Type -in @('CreateResourceAccount', 'CreateEventGridSubscription') -and $before.Exists) {
        throw "Creation target now exists: $($Context.Target)."
    }
    if ($null -eq $Desired) { $Desired = Get-TpeDesiredState $Type $Context $before }
    $entry = [ordered]@{
        EntryId = [guid]::NewGuid().ToString(); SourceEntryId = $SourceEntryId
        Type = $Type; Target = $Context.Target; Context = $Context
        Before = $before; Desired = $Desired; After = $null; Status = 'Started'
        StartedAtUtc = [datetime]::UtcNow.ToString('o'); CompletedAtUtc = $null; Error = $null
    }
    $Journal.Entries = @($Journal.Entries) + @($entry)
    Write-TpeDurableJson $Path $Journal
    try {
        & $Do | Out-Null
        $end = [datetime]::UtcNow.AddSeconds($VerificationSeconds)
        do {
            $entry.After = Get-TpeOperationState $Type $Context
            $verified = if ($Type -in @('CreateResourceAccount', 'CreateEventGridSubscription')) { $entry.After.Exists }
                else { Test-TpeStateEqual $entry.After $Desired }
            if ($verified) { break }
            if ([datetime]::UtcNow -ge $end) { throw "Write returned but state did not converge for $Type / $($Context.Target)." }
            Start-Sleep -Seconds 3
        } while ($true)
        $entry.Status = 'Done'
        $entry.CompletedAtUtc = [datetime]::UtcNow.ToString('o')
        Write-TpeDurableJson $Path $Journal
    }
    catch {
        $entry.Status = 'Failed'
        $entry.Error = $_.Exception.Message
        $entry.CompletedAtUtc = [datetime]::UtcNow.ToString('o')
        Write-TpeDurableJson $Path $Journal
        throw
    }
}

function Read-TpeJournal {
    param([string]$Path)
    if (!(Test-Path $Path -PathType Leaf)) { throw [ArgumentException]::new('No change journal exists. This run requires manual rollback.') }
    $j = Get-Content $Path -Raw | ConvertFrom-Json -AsHashtable
    if ($j.SchemaVersion -ne '1.0' -or !$j.JournalId -or !$j.TenantId -or $j.Entries -isnot [array]) {
        throw [ArgumentException]::new('Invalid change journal; automatic rollback is not available.')
    }
    $tenantId = [guid]::Empty
    if (![guid]::TryParse([string]$j.TenantId, [ref]$tenantId) -or $tenantId -eq [guid]::Empty) { throw 'Journal tenant ID is invalid.' }
    foreach ($entry in $j.Entries) {
        if (!$entry.EntryId -or $entry.Status -notin @('Started', 'Done', 'Failed') -or !$entry.Context -or !$entry.Before -or !$entry.Desired) {
            throw [ArgumentException]::new('Incomplete change journal entry; manual inspection is required.')
        }
        if ($entry.Type -in @('Association', 'Synchronize', 'VoiceRoutingPolicy', 'NumberAssignment')) {
            $objectId = [guid]::Empty
            if (![guid]::TryParse([string]$entry.Context.ObjectId, [ref]$objectId) -or $objectId -eq [guid]::Empty -or
                $entry.Before.ObjectId -ne $entry.Context.ObjectId -or $entry.Desired.ObjectId -ne $entry.Context.ObjectId -or
                $entry.Target -ne $entry.Context.Target) {
                throw [ArgumentException]::new('Journal Resource Account identity does not match the captured states.')
            }
        }
    }
    if (@($j.Entries | Group-Object EntryId | Where-Object Count -GT 1).Count) { throw 'Duplicate change journal entry IDs.' }
    $j
}

function Get-TpeManualReason {
    param($Entry)
    if ($Entry.Type -eq 'CreateResourceAccount') { return 'New Resource Account deletion requires separately approved manual cleanup.' }
    if ($Entry.Type -eq 'CreateEventGridSubscription') { return 'Event Grid subscription cleanup is manual in this release; verify ownership, delivery and later changes.' }
    if ($Entry.Type -notin @('Association', 'Synchronize', 'VoiceRoutingPolicy', 'NumberAssignment')) { return 'Operation has no supported automatic inverse.' }
    if ($Entry.Context.CreatedInRun) { return 'Changes to an account created by this run require manual cleanup; the account is retained.' }
    if ($Entry.Type -eq 'Association' -and (!$Entry.Before.ApplicationId -or !$Entry.Before.AcsResourceId)) {
        return 'Clearing a prior empty application/ACS association has no verified inverse in this release.'
    }
    if ($Entry.Type -eq 'NumberAssignment') {
        if (@($Entry.Before.Assignments).Count -gt 1 -or @($Entry.Desired.Assignments).Count -gt 1) { return 'Multiple/alternate number assignments require manual recovery.' }
        foreach ($n in $Entry.Before.Numbers) {
            if (($n.OwnerId -and $n.OwnerId -ne $Entry.Context.ObjectId) -or ($n.OwnerId -and $n.Category -ne 'Primary')) {
                return 'The captured number had another owner or a non-primary assignment; restore it through an approved manual workflow.'
            }
        }
    }
    ''
}

function Get-TpeRollbackProgress {
    param([string]$JournalPath, [string]$SourceHash)
    $path = Join-Path (Split-Path $JournalPath) 'Teams-TPE-Rollback-Journal.json'
    if (!(Test-Path $path)) { return $null }
    $progress = Read-TpeJournal $path
    if ($progress.SourceJournalSha256 -ne $SourceHash) { throw 'Rollback journal does not match the source change journal. Do not edit saved evidence.' }
    $progress
}

function Get-TpeRollbackPlan {
    param([string]$JournalPath, [string]$EntryId)
    $journal = Read-TpeJournal $JournalPath
    $hash = (Get-FileHash $JournalPath -Algorithm SHA256).Hash
    $progress = Get-TpeRollbackProgress $JournalPath $hash
    $entries = @($journal.Entries)
    if ($EntryId) { $entries = @($entries | Where-Object EntryId -EQ $EntryId) }
    [array]::Reverse($entries)
    $blockedTargets = @{}
    $rows = foreach ($entry in $entries) {
        $dependencyKey = if ($entry.Context.Contains('ObjectId')) { $entry.Context.ObjectId } else { $entry.Target }
        $status = 'Ready'; $reason = ''; $current = $null
        $manual = Get-TpeManualReason $entry
        if ($manual) { $status = 'Manual'; $reason = $manual }
        elseif ($entry.Type -eq 'Synchronize') { $status = 'Covered'; $reason = 'Synchronization is repeated after association restoration, not reversed independently.' }
        else {
            try {
                $current = Get-TpeOperationState $entry.Type $entry.Context
                $attempts = if ($progress) { @($progress.Entries | Where-Object SourceEntryId -EQ $entry.EntryId) } else { @() }
                if (Test-TpeStateEqual $current $entry.Before) {
                    $pendingSync = $entry.Type -eq 'Association' -and $attempts.Count -and
                        ($attempts[-1].Type -ne 'Synchronize' -or $attempts[-1].Status -ne 'Done')
                    if ($pendingSync) { $reason = 'Original values restored; synchronization/verification still needs to finish.' }
                    else { $status = 'AlreadyRestored'; $reason = 'Live state already matches the captured original state.' }
                }
                elseif (!(Test-TpeStateEqual $current $entry.Desired)) {
                    $checkpoint = @($attempts | Where-Object {
                        (Test-TpeStateEqual $current $_.Before) -or (Test-TpeStateEqual $current $_.Desired)
                    })
                    if ($checkpoint.Count) { $reason = 'Resuming from a recorded rollback checkpoint.' }
                    else { $status = 'Conflict'; $reason = 'Live state matches neither the original nor a recorded expected state. No overwrite is allowed.' }
                }
            }
            catch { $status = 'Unavailable'; $reason = $_.Exception.Message }
        }
        if ($blockedTargets.ContainsKey($dependencyKey)) {
            $status = 'Blocked'; $reason = 'A later dependent operation requires attention before this target can be restored.'
        }
        if ($status -in @('Manual', 'Conflict', 'Unavailable', 'Blocked')) { $blockedTargets[$dependencyKey] = $true }
        [ordered]@{
            EntryId = $entry.EntryId; Type = $entry.Type; Target = $entry.Target
            Status = $status; Reason = $reason; Before = $entry.Before; Current = $current; ExpectedAfter = $entry.Desired
        }
    }
    [ordered]@{
        SchemaVersion = '1.0'; JournalId = $journal.JournalId; TenantId = $journal.TenantId
        SourceJournalSha256 = $hash; CreatedAtUtc = [datetime]::UtcNow.ToString('o'); Entries = @($rows)
    }
}

function Invoke-TpeRestoreEntry {
    param($Entry, $Current, $Progress, [string]$ProgressPath)
    $ctx = $Entry.Context
    $original = $Entry.Before
    $checkpoint = Copy-TpeState $Current
    if ($Entry.Type -eq 'Association') {
        if (!(Test-TpeStateEqual $Current $original)) {
            Invoke-TpeRecordedChange $Progress $ProgressPath Association $ctx {
                Set-CsOnlineApplicationInstance -Identity $ctx.ObjectId -ApplicationId $original.ApplicationId -AcsResourceId $original.AcsResourceId -ErrorAction Stop
            } -Desired $original -SourceEntryId $Entry.EntryId -ExpectedBefore $checkpoint
            $checkpoint = Copy-TpeState $original
        }
        Invoke-TpeRecordedChange $Progress $ProgressPath Synchronize $ctx {
            Sync-CsOnlineApplicationInstance -ObjectId $ctx.ObjectId -ApplicationId $original.ApplicationId -AcsResourceId $original.AcsResourceId -ErrorAction Stop
        } -Desired $original -SourceEntryId $Entry.EntryId -ExpectedBefore $checkpoint
        return
    }
    if ($Entry.Type -eq 'VoiceRoutingPolicy') {
        Invoke-TpeRecordedChange $Progress $ProgressPath VoiceRoutingPolicy $ctx {
            $policy = if ($original.DirectPolicy) { $original.DirectPolicy } else { $null }
            Grant-CsOnlineVoiceRoutingPolicy -Identity $ctx.ObjectId -PolicyName $policy -ErrorAction Stop
        } -Desired $original -SourceEntryId $Entry.EntryId -ExpectedBefore $checkpoint
        return
    }
    # Each inverse number write has its own durable checkpoint, including location and voice-enable changes.
    $desired = Copy-TpeState $Current
    foreach ($n in @($Current.Assignments)) {
        if ($n.Number -notin @($original.Assignments | ForEach-Object Number)) {
            $desired.Assignments = @()
            $desired.EnterpriseVoiceEnabled = $false
            foreach ($item in $desired.Numbers) { if ($item.Number -eq $n.Number) { $item.OwnerId = ''; $item.Category = '' } }
            Invoke-TpeRecordedChange $Progress $ProgressPath NumberAssignment $ctx {
                Remove-CsPhoneNumberAssignment -Identity $ctx.ObjectId -TelephoneNumber $n.Number -NumberType $n.NumberType -ErrorAction Stop
            } -Desired (Copy-TpeState $desired) -SourceEntryId $Entry.EntryId -ExpectedBefore $checkpoint
            $checkpoint = Copy-TpeState $desired
        }
    }
    foreach ($n in @($original.Assignments)) {
        $desired.EnterpriseVoiceEnabled = $true
        foreach ($item in $desired.Numbers) {
            if ($item.Number -eq $n.Number) { $item.OwnerId = $ctx.ObjectId; $item.NumberType = $n.NumberType; $item.Category = $n.Category; $item.LocationId = $n.LocationId }
        }
        $desired.Assignments = @($desired.Numbers | Where-Object OwnerId -EQ $ctx.ObjectId)
        Invoke-TpeRecordedChange $Progress $ProgressPath NumberAssignment $ctx {
            $location = if ($n.LocationId) { $n.LocationId } else { 'null' }
            Set-CsPhoneNumberAssignment -Identity $ctx.ObjectId -TelephoneNumber $n.Number -NumberType $n.NumberType -LocationId $location -ErrorAction Stop
        } -Desired (Copy-TpeState $desired) -SourceEntryId $Entry.EntryId -ExpectedBefore $checkpoint
        $checkpoint = Copy-TpeState $desired
    }
    foreach ($n in $original.Numbers) {
        $item = @($desired.Numbers | Where-Object Number -EQ $n.Number)[0]
        if ($item.LocationId -ne $n.LocationId) {
            $item.LocationId = $n.LocationId
            $desired.Assignments = @($desired.Numbers | Where-Object OwnerId -EQ $ctx.ObjectId)
            Invoke-TpeRecordedChange $Progress $ProgressPath NumberAssignment $ctx {
                $location = if ($n.LocationId) { $n.LocationId } else { 'null' }
                Set-CsPhoneNumberAssignment -TelephoneNumber $n.Number -LocationId $location -ErrorAction Stop
            } -Desired (Copy-TpeState $desired) -SourceEntryId $Entry.EntryId -ExpectedBefore $checkpoint
            $checkpoint = Copy-TpeState $desired
        }
    }
    if ($desired.EnterpriseVoiceEnabled -ne $original.EnterpriseVoiceEnabled) {
        $desired.EnterpriseVoiceEnabled = $original.EnterpriseVoiceEnabled
        Invoke-TpeRecordedChange $Progress $ProgressPath NumberAssignment $ctx {
            Set-CsPhoneNumberAssignment -Identity $ctx.ObjectId -EnterpriseVoiceEnabled $original.EnterpriseVoiceEnabled -ErrorAction Stop
        } -Desired (Copy-TpeState $desired) -SourceEntryId $Entry.EntryId -ExpectedBefore $checkpoint
    }
}

function Invoke-TpeRollback {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([string]$JournalPath, [System.Collections.IDictionary]$Preview, [string]$ResultPath)
    $source = Read-TpeJournal $JournalPath
    $hash = (Get-FileHash $JournalPath -Algorithm SHA256).Hash
    if ($hash -ne $Preview.SourceJournalSha256 -or $source.JournalId -ne $Preview.JournalId -or $source.TenantId -ne $Preview.TenantId) {
        throw 'Rollback preview no longer matches the original journal.'
    }
    $progressPath = Join-Path (Split-Path $JournalPath) 'Teams-TPE-Rollback-Journal.json'
    $progress = Get-TpeRollbackProgress $JournalPath $hash
    if (!$progress) {
        $progress = New-TpeJournal $source.TenantId $source.InputSha256
        $progress.SourceJournalSha256 = $hash
    }
    $result = [ordered]@{ TenantId = $source.TenantId; SourceJournalSha256 = $hash; Status = 'Running'; Entries = @() }
    $blocked = @{}
    $entries = @($source.Entries); [array]::Reverse($entries)
    foreach ($entry in $entries) {
        $dependencyKey = if ($entry.Context.Contains('ObjectId')) { $entry.Context.ObjectId } else { $entry.Target }
        $plan = Get-TpeRollbackPlan $JournalPath -EntryId $entry.EntryId
        $row = @($plan.Entries | Where-Object EntryId -EQ $entry.EntryId)[0]
        $outcome = $row.Status; $detail = $row.Reason
        if ($blocked.ContainsKey($dependencyKey)) { $outcome = 'Blocked'; $detail = 'A later dependent operation requires attention; no earlier operation on this target will be reversed.' }
        elseif ($row.Status -eq 'Ready') {
            $approved = @($Preview.Entries | Where-Object { $_.EntryId -eq $entry.EntryId -and $_.Status -eq 'Ready' })
            if (!$approved.Count) { $outcome = 'Conflict'; $detail = 'This restoration was not eligible in the approved preview. Create a fresh preview.' }
            elseif ($PSCmdlet.ShouldProcess($entry.Target, "Restore $($entry.Type) from captured state")) {
                try {
                    # Check again immediately before writing; Teams does not provide an atomic compare-and-swap.
                    $current = Get-TpeOperationState $entry.Type $entry.Context
                    if (!(Test-TpeStateEqual $current $row.Current)) { throw 'Live state changed after the rollback check. No overwrite is allowed.' }
                    Invoke-TpeRestoreEntry $entry $current $progress $progressPath
                    $restored = Get-TpeOperationState $entry.Type $entry.Context
                    if (!(Test-TpeStateEqual $restored $entry.Before)) { throw 'Restoration did not reproduce the original state.' }
                    $outcome = 'Restored'; $detail = 'Original state verified.'
                }
                catch { $outcome = 'Failed'; $detail = $_.Exception.Message; Write-Warning "Rollback failed for $($entry.Target): $detail" }
            }
            else { $outcome = if ($WhatIfPreference) { 'WhatIf' } else { 'Declined' } }
        }
        if ($outcome -in @('Manual', 'Conflict', 'Unavailable', 'Failed', 'Declined', 'Blocked')) { $blocked[$dependencyKey] = $true }
        $result.Entries += [ordered]@{ EntryId = $entry.EntryId; Type = $entry.Type; Target = $entry.Target; Outcome = $outcome; Detail = $detail }
        Write-TpeDurableJson $ResultPath $result
    }
    $result.Status = if (@($result.Entries | Where-Object Outcome -NotIn @('Restored', 'AlreadyRestored', 'Covered', 'WhatIf')).Count) { 'NeedsAttention' } else { 'Succeeded' }
    Write-TpeDurableJson $ResultPath $result
    $result
}

Export-ModuleMember -Function Write-TpeDurableJson, New-TpeJournal, Invoke-TpeRecordedChange, Read-TpeJournal, Get-TpeRollbackPlan, Invoke-TpeRollback, New-TpeNumberContext
