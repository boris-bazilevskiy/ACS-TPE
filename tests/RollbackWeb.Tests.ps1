#requires -Version 7.2
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }

BeforeAll {
    $root = Split-Path $PSScriptRoot
    Import-Module (Join-Path $root 'src\TpeRollback.psm1') -Force
    Import-Module (Join-Path $root 'web\WebUI.psm1') -Force
    function Complete-RollbackPreview {
        $previewId = Start-RollbackRun $kit migration-source RollbackPreview
        $previewDir = Join-Path $kit "output\$previewId"
        $status = Get-Content "$previewDir\run-status.json" -Raw | ConvertFrom-Json -AsHashtable
        $status.Status = 'Succeeded'
        $status | ConvertTo-Json | Set-Content "$previewDir\run-status.json"
        $plan = [ordered]@{
            SchemaVersion = '1.0'; JournalId = $sourceJournal.JournalId; TenantId = $tenant
            SourceJournalSha256 = $status.SourceJournalSha256
            Entries = @(@{ EntryId = 'one'; Status = 'Ready'; Type = 'VoiceRoutingPolicy'; Target = 'ra@contoso.com' })
        }
        Write-TpeDurableJson "$previewDir\Rollback-Preview.json" $plan
        $previewId
    }
}

Describe 'Rollback web workflow' {
    BeforeEach {
        $tenant = '11111111-1111-4111-8111-111111111111'
        $kit = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $sourceDir = Join-Path $kit 'output\migration-source'
        $null = New-Item $sourceDir -ItemType Directory -Force
        $null = New-Item (Join-Path $kit 'templates') -ItemType Directory
        Copy-Item (Join-Path $root 'templates\tpe-provisioning-input*.json') (Join-Path $kit 'templates')
        [ordered]@{
            RunId = 'migration-source'; Kind = 'Migration'; Mode = 'Execute'; Status = 'Failed'
            TenantId = $tenant; InputSha256 = 'input-hash'
        } | ConvertTo-Json | Set-Content "$sourceDir\run-status.json"
        $sourceJournal = New-TpeJournal $tenant 'input-hash'
        Write-TpeDurableJson "$sourceDir\Teams-TPE-Change-Journal.json" $sourceJournal
        Mock Start-Process {} -ModuleName WebUI
    }
    It 'allows rollback previews after failed execution and retains source binding' {
        $id = Start-RollbackRun $kit migration-source RollbackPreview
        $detail = Get-RunDetail $kit $id
        $detail.run.SourceRunId | Should -Be 'migration-source'
        $detail.run.SourceJournalSha256 | Should -Be (Get-FileHash "$sourceDir\Teams-TPE-Change-Journal.json").Hash
        $detail.run.Mode | Should -Be 'RollbackPreview'
        (Get-MigrationOverview $kit).runs.Count | Should -Be 2
        Should -Invoke Start-Process -ModuleName WebUI -Times 1 -Exactly
    }
    It 'rejects historical runs without journals and runs against a different tenant' {
        $sourceJournal.TenantId = '22222222-2222-4222-8222-222222222222'
        Write-TpeDurableJson "$sourceDir\Teams-TPE-Change-Journal.json" $sourceJournal
        { Start-RollbackRun $kit migration-source RollbackPreview } | Should -Throw '*does not match*'
        Remove-Item "$sourceDir\Teams-TPE-Change-Journal.json"
        { Start-RollbackRun $kit migration-source RollbackPreview } | Should -Throw '*manual recovery*'
        Should -Invoke Start-Process -ModuleName WebUI -Times 0 -Exactly
    }
    It 'requires rollback preview evidence, the reviewed hash and exact tenant confirmation' {
        { Start-RollbackRun $kit migration-source RollbackExecute } | Should -Throw '*preview and its hash*'
        $previewId = Complete-RollbackPreview
        $hash = (Get-RunDetail $kit $previewId).rollbackPreviewSha256
        { Start-RollbackRun $kit migration-source RollbackExecute $previewId wrong "ROLLBACK $tenant" } | Should -Throw '*changed*'
        { Start-RollbackRun $kit migration-source RollbackExecute $previewId $hash yes } | Should -Throw '*exact tenant ID*'
        Add-Content "$kit\output\$previewId\Rollback-Preview.json" ' '
        { Start-RollbackRun $kit migration-source RollbackExecute $previewId $hash "ROLLBACK $tenant" } | Should -Throw '*changed*'
    }
    It 'rejects a changed source journal after review' {
        $previewId = Complete-RollbackPreview
        $hash = (Get-RunDetail $kit $previewId).rollbackPreviewSha256
        Add-Content "$sourceDir\Teams-TPE-Change-Journal.json" ' '
        { Start-RollbackRun $kit migration-source RollbackExecute $previewId $hash "ROLLBACK $tenant" } | Should -Throw '*changed*'
    }
    It 'reserves the shared lock, snapshots exact reviewed bytes and consumes failed attempts' {
        $previewId = Complete-RollbackPreview
        $detail = Get-RunDetail $kit $previewId
        $id = Start-RollbackRun $kit migration-source RollbackExecute $previewId $detail.rollbackPreviewSha256 "ROLLBACK $tenant"
        [Convert]::ToHexString([IO.File]::ReadAllBytes("$kit\output\$id\rollback-preview-approved.json")) |
            Should -Be ([Convert]::ToHexString([IO.File]::ReadAllBytes("$kit\output\$previewId\Rollback-Preview.json")))
        { Start-RollbackRun $kit migration-source RollbackPreview } | Should -Throw '*still running*'
        $statusPath = "$kit\output\$id\run-status.json"
        $status = Get-Content $statusPath -Raw | ConvertFrom-Json -AsHashtable
        $status.Status = 'Failed'; $status | ConvertTo-Json | Set-Content $statusPath
        { Start-RollbackRun $kit migration-source RollbackExecute $previewId $detail.rollbackPreviewSha256 "ROLLBACK $tenant" } | Should -Throw '*already been used*'
        { Start-RollbackRun $kit migration-source RollbackPreview } | Should -Not -Throw
    }
    It 'persists a process launch failure' {
        Mock Start-Process { throw 'cannot launch worker' } -ModuleName WebUI
        { Start-RollbackRun $kit migration-source RollbackPreview } | Should -Throw '*cannot launch*'
        $failed = @(Get-RunList $kit | Where-Object mode -EQ 'RollbackPreview')
        $failed[0].status | Should -Be 'Failed'
    }
    It 'rejects changed evidence in the child before sign-in or any service call' {
        $null = New-Item "$kit\web" -ItemType Directory
        Copy-Item (Join-Path $root 'web\Start-RollbackRun.ps1'), (Join-Path $root 'web\WebUI.psm1') "$kit\web"
        $id = Start-RollbackRun $kit migration-source RollbackPreview
        Add-Content "$sourceDir\Teams-TPE-Change-Journal.json" ' '
        & (Get-Process -Id $PID).Path -NoProfile -File "$kit\web\Start-RollbackRun.ps1" -OutputPath "$kit\output\$id" 6>$null
        $LASTEXITCODE | Should -Be 1
        (Get-RunDetail $kit $id).run.Error | Should -BeLike '*changed before rollback*'
    }
    It 'launches a <Mode> worker and preserves its <Outcome> outcome' -ForEach @(
        @{ Mode = 'RollbackPreview'; Outcome = 'Succeeded' },
        @{ Mode = 'RollbackExecute'; Outcome = 'NeedsAttention' }
    ) {
        $null = New-Item "$kit\web" -ItemType Directory
        Copy-Item (Join-Path $root 'web\Start-RollbackRun.ps1'), (Join-Path $root 'web\WebUI.psm1') "$kit\web"
        @'
[CmdletBinding(SupportsShouldProcess)]
param([string]$JournalPath, [string]$OutputPath, [string]$PreviewPath, [string]$ExpectedPreviewHash, [switch]$Execute)
$mode = if ($Execute) { 'RollbackExecute' } else { 'RollbackPreview' }
Set-Content (Join-Path $OutputPath 'observed-mode.txt') $mode -Confirm:$false
@{ Status = 'NeedsAttention' }
'@ | Set-Content "$kit\Invoke-TeamsTpeRollback.ps1"
        if ($Mode -eq 'RollbackExecute') {
            $previewId = Complete-RollbackPreview
            $hash = (Get-RunDetail $kit $previewId).rollbackPreviewSha256
            $id = Start-RollbackRun $kit migration-source RollbackExecute $previewId $hash "ROLLBACK $tenant"
        }
        else { $id = Start-RollbackRun $kit migration-source RollbackPreview }
        & (Get-Process -Id $PID).Path -NoProfile -File "$kit\web\Start-RollbackRun.ps1" -OutputPath "$kit\output\$id" 6>$null
        $LASTEXITCODE | Should -Be 0
        (Get-Content "$kit\output\$id\observed-mode.txt").Trim() | Should -Be $Mode
        (Get-RunDetail $kit $id).run.Status | Should -Be $Outcome
    }
}
