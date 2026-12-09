Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Helpers for the local web UI. Every path that comes from a request is validated here against a strict
# name pattern and resolved inside the toolkit root, so the API cannot read or write outside config/ and output/.

$script:NamePattern = '^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$'
$script:SecretMask = '********'

function Get-ToolkitPath {
    param([string]$Root, [ValidateSet('config', 'output', 'templates')][string]$Area, [string]$Name)
    $base = [IO.Path]::GetFullPath((Join-Path $Root $Area))
    if (!$Name) { return $base }
    if ($Name -notmatch $script:NamePattern -or $Name.Contains('..')) { throw [ArgumentException]::new("Invalid name: $Name") }
    $full = [IO.Path]::GetFullPath((Join-Path $base $Name))
    if (!$full.StartsWith($base + [IO.Path]::DirectorySeparatorChar)) { throw [ArgumentException]::new("Invalid name: $Name") }
    $full
}

function Read-JsonFile([string]$Path) {
    if (!(Test-Path $Path)) { return $null }
    $raw = Get-Content $Path -Raw
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    $raw | ConvertFrom-Json -AsHashtable
}

# Reads one value from a parsed JSON object. Evidence files can be partial or from older versions, and strict
# mode throws on a missing property, so dashboard code reads optional fields through this helper.
function Get-JsonValue($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { if ($Object.Contains($Name)) { return $Object[$Name] } else { return $null } }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { $p.Value } else { $null }
}

function Read-CsvFile([string]$Path) {
    if (!(Test-Path $Path)) { return $null }
    # License exports write the text "No matching rows" instead of an empty CSV (as the original script did).
    if (((Get-Content $Path -TotalCount 1) -replace '^﻿', '').Trim() -eq 'No matching rows') { return , @() }
    , @(Import-Csv $Path)
}

#region Configs

# Connection strings are parsed the same way as Parse-ACSConnectionString in MigrationToolkit.psm1:
# split on ';', split each part on the first '=', and trim/case-fold the key name. Masking and restoring
# use this parser so 'accesskey = …' or 'AccessKey=…' can never slip through unmasked.
function Get-AcsAccessKey {
    param([string]$ConnectionString)
    foreach ($part in ([string]$ConnectionString).Split(';')) {
        $kv = $part -split '=', 2
        if ($kv.Count -eq 2 -and $kv[0].Trim().ToLowerInvariant() -eq 'accesskey') { return $kv[1].Trim() }
    }
    $null
}

function Set-AcsAccessKey {
    # Returns the connection string with every accesskey part replaced by 'accesskey=<Value>'.
    param([string]$ConnectionString, [string]$Value)
    $parts = foreach ($part in ([string]$ConnectionString).Split(';')) {
        $kv = $part -split '=', 2
        if ($kv.Count -eq 2 -and $kv[0].Trim().ToLowerInvariant() -eq 'accesskey') { "accesskey=$Value" } else { $part }
    }
    $parts -join ';'
}

function Hide-ConfigSecret {
    param([System.Collections.IDictionary]$Config)
    $c = $Config | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable
    if ($c.Contains('ACS') -and $c.ACS -and $c.ACS.Contains('ConnectionString') -and $c.ACS.ConnectionString) {
        $key = Get-AcsAccessKey $c.ACS.ConnectionString
        if ($key -and $key -ne 'REPLACE_ME') { $c.ACS.ConnectionString = Set-AcsAccessKey $c.ACS.ConnectionString $script:SecretMask }
    }
    $c
}

function Get-ConfigScenario([System.Collections.IDictionary]$Config) {
    if (Get-JsonValue (Get-JsonValue $Config 'D365') 'Enabled') { 'ACS + D365 Contact Center → Teams' } else { 'ACS → Teams only' }
}

function Get-ConfigList {
    param([string]$Root)
    $dir = Get-ToolkitPath $Root config
    $templates = @(Get-ChildItem $dir -Filter '*.sample.json' -File | ForEach-Object {
            $c = Read-JsonFile $_.FullName
            [ordered]@{ name = $_.Name; scenario = Get-ConfigScenario $c }
        })
    $configs = @(Get-ChildItem $dir -Filter '*.json' -File |
        Where-Object { $_.Name -notlike '*.sample.json' -and $_.Name -notlike 'tpe-provisioning-input*' -and $_.Name -notlike 'Teams-TPE-*' } |
        Sort-Object LastWriteTime -Descending | ForEach-Object {
            $c = Read-JsonFile $_.FullName
            [ordered]@{
                name     = $_.Name
                scenario = Get-ConfigScenario $c
                tenantId = Get-JsonValue $c 'TenantId'
                customer = Get-JsonValue (Get-JsonValue $c 'Assessment') 'CustomerName'
                modified = $_.LastWriteTimeUtc.ToString('o')
                problems = @(Test-AssessmentConfigSafety $c -Mode Plan)
                # Licensing-only runs need no ACS details, so they can be ready earlier.
                licensingProblems = @(Test-AssessmentConfigSafety $c -Mode Licensing)
            }
        })
    [ordered]@{ templates = $templates; configs = $configs }
}

function Get-ConfigDetail {
    param([string]$Root, [string]$Name)
    $path = Get-ToolkitPath $Root config $Name
    if (!(Test-Path $path)) { return $null }
    $c = Read-JsonFile $path
    [ordered]@{ name = $Name; config = (Hide-ConfigSecret $c); problems = @(Test-AssessmentConfigSafety $c -Mode Plan); licensingProblems = @(Test-AssessmentConfigSafety $c -Mode Licensing) }
}

function New-ConfigFromTemplate {
    param([string]$Root, [string]$Name, [string]$Template)
    if ($Name -notlike '*.json') { $Name = "$Name.json" }
    if ($Name -like '*.sample.json' -or $Name -like 'tpe-provisioning-input*') { throw [ArgumentException]::new('Choose a different name; sample and provisioning-input names are reserved.') }
    if ($Template -notlike '*.sample.json') { throw [ArgumentException]::new('Template must be a *.sample.json file.') }
    $src = Get-ToolkitPath $Root config $Template
    $dst = Get-ToolkitPath $Root config $Name
    if (!(Test-Path $src)) { throw [ArgumentException]::new("Template not found: $Template") }
    if (Test-Path $dst) { throw [ArgumentException]::new("A config named $Name already exists.") }
    Copy-Item $src $dst
    $Name
}

function Save-Config {
    # Saves an edited config. The read-only safety flags are always forced to their safe values, and a
    # masked access key in the request keeps the key already stored on disk.
    param([string]$Root, [string]$Name, [System.Collections.IDictionary]$Config)
    $path = Get-ToolkitPath $Root config $Name
    if ($Name -like '*.sample.json' -or $Name -like 'tpe-provisioning-input*') { throw [ArgumentException]::new('Samples and provisioning input cannot be edited here.') }
    if (!(Test-Path $path)) { throw [ArgumentException]::new("Config not found: $Name") }
    $existing = Read-JsonFile $path
    if ($Config.Contains('ACS') -and $Config.ACS -and (Get-AcsAccessKey $Config.ACS.ConnectionString) -eq $script:SecretMask) {
        $oldKey = if ($existing -and $existing.Contains('ACS') -and $existing.ACS) { Get-AcsAccessKey $existing.ACS.ConnectionString } else { $null }
        if (!$oldKey -or $oldKey -eq 'REPLACE_ME') { throw [ArgumentException]::new('No stored access key to keep. Paste the ACS access key.') }
        $Config.ACS.ConnectionString = Set-AcsAccessKey $Config.ACS.ConnectionString $oldKey
    }
    foreach ($s in 'Assessment', 'Migration', 'Porting') { if (!$Config.Contains($s) -or $null -eq $Config[$s]) { $Config[$s] = [ordered]@{} } }
    $Config.Assessment.ReadOnly = $true
    $Config.Migration.AllowExecution = $false
    $Config.Porting.ReleaseFromACSBeforeMove = $false
    $Config | ConvertTo-Json -Depth 20 | Set-Content $path -Encoding utf8
    Get-ConfigDetail $Root $Name
}

#endregion

#region Runs

function Get-RunStatus {
    param([string]$RunPath)
    $s = Read-JsonFile (Join-Path $RunPath 'run-status.json')
    if (!$s -or !$s.Contains('Status')) {
        # Folders without a status file come from older command-line runs. Assessment-Summary.json is written
        # part-way through, so a run counts as complete only when every later evidence file exists too.
        $summary = Read-JsonFile (Join-Path $RunPath 'Assessment-Summary.json')
        $expected = @('Assessment-Summary.json', 'Teams-Readiness-Status.csv', 'D365-Topology-Status.csv')
        if ((Get-JsonValue $summary 'Mode') -ne 'Assess') { $expected += 'Migration-Plan.json' }
        $done = @($expected | Where-Object { !(Test-Path (Join-Path $RunPath $_)) }).Count -eq 0
        return [ordered]@{ Status = $(if ($done) { 'Succeeded' } else { 'Incomplete' }); Source = 'CLI' }
    }
    if ((Get-JsonValue $s 'Status') -eq 'Running') {
        $runPid = Get-JsonValue $s 'Pid'
        $startedAt = Get-JsonValue $s 'StartedAtUtc'
        if ($runPid) {
            $p = Get-Process -Id ([int]$runPid) -ErrorAction SilentlyContinue
            if (!$p -or $p.HasExited) { $s.Status = 'Interrupted' }
        }
        elseif ($startedAt -and ([datetime]::UtcNow - ([datetime]$startedAt).ToUniversalTime()).TotalMinutes -gt 2) {
            # Reserved by the web UI but the child process never reported in.
            $s.Status = 'Interrupted'
        }
    }
    $s
}

function Get-RunList {
    param([string]$Root)
    $dir = Get-ToolkitPath $Root output
    @(Get-ChildItem $dir -Directory | Where-Object Name -Match $script:NamePattern | Sort-Object CreationTimeUtc -Descending | ForEach-Object {
            $sum = Read-JsonFile (Join-Path $_.FullName 'Assessment-Summary.json')
            $rep = Read-JsonFile (Join-Path $_.FullName 'Readiness-Report.json')
            $st = Get-RunStatus $_.FullName
            [ordered]@{
                id        = $_.Name
                status    = $st.Status
                kind      = Get-JsonValue $st 'Kind'
                mode      = Get-JsonValue $st 'Mode'
                inputSha256 = Get-JsonValue $st 'InputSha256'
                previewId = Get-JsonValue $st 'PreviewId'
                sourceRunId = Get-JsonValue $st 'SourceRunId'
                demo      = [bool]($st.Contains('Demo') -and $st.Demo)
                config    = if ($st.Contains('ConfigName')) { $st.ConfigName } else { $null }
                started   = if ($st.Contains('StartedAtUtc')) { $st.StartedAtUtc } else { $_.CreationTimeUtc.ToString('o') }
                scenario  = if ($sum) { Get-JsonValue $sum 'AssessmentScenario' } else { Get-JsonValue $rep 'Scenario' }
                verdict   = Get-JsonValue $rep 'OverallVerdict'
                numbers   = if ($sum) { [int](Get-JsonValue $sum 'DirectOffer') + [int](Get-JsonValue $sum 'DirectRouting') + [int](Get-JsonValue $sum 'Unknown') } else { $null }
                blockers  = Get-JsonValue $sum 'Blockers'
            }
        })
}

function Get-RunDetail {
    param([string]$Root, [string]$Id)
    $p = Get-ToolkitPath $Root output $Id
    if (!(Test-Path $p -PathType Container)) { return $null }
    $plan = Read-JsonFile (Join-Path $p 'Migration-Plan.json')
    $summary = Read-JsonFile (Join-Path $p 'Assessment-Summary.json')
    $steps = Join-Path $p 'Customer-Domain-Steps.md'
    [ordered]@{
        id             = $Id
        run            = Get-RunStatus $p
        summary        = $summary
        plan           = $plan
        provisioningAudit = Read-JsonFile (Join-Path $p 'Teams-TPE-Provisioning-Audit.json')
        provisioningResults = Read-CsvFile (Join-Path $p 'Teams-TPE-Provisioning-Result.csv')
        changeJournal = Read-JsonFile (Join-Path $p 'Teams-TPE-Change-Journal.json')
        rollbackPreview = Read-JsonFile (Join-Path $p 'Rollback-Preview.json')
        rollbackPreviewSha256 = if (Test-Path (Join-Path $p 'Rollback-Preview.json')) { (Get-FileHash (Join-Path $p 'Rollback-Preview.json') -Algorithm SHA256).Hash } else { $null }
        rollbackResult = Read-JsonFile (Join-Path $p 'Rollback-Result.json')
        reconciliation = Read-CsvFile (Join-Path $p 'Number-Reconciliation.csv')
        domains        = Read-CsvFile (Join-Path $p 'Domain-And-FQDN-Readiness.csv')
        teamsStatus    = Read-CsvFile (Join-Path $p 'Teams-Readiness-Status.csv')
        d365Status     = Read-CsvFile (Join-Path $p 'D365-Topology-Status.csv')
        license        = Read-JsonFile (Join-Path $p 'Teams-RA-License-Capacity.json')
        porting        = Read-CsvFile (Join-Path $p 'DirectOffer-Porting-Package.csv')
        licensing      = Read-JsonFile (Join-Path $p 'License-Readiness-Summary.json')
        licenseFindings = Read-CsvFile (Join-Path $p 'License-Readiness-Findings.csv')
        skuInventory   = Read-CsvFile (Join-Path $p 'License-SKU-Inventory.csv')
        report         = Read-JsonFile (Join-Path $p 'Readiness-Report.json')
        reportMarkdown = if (Test-Path (Join-Path $p 'Readiness-Report.md')) { Get-Content (Join-Path $p 'Readiness-Report.md') -Raw } else { $null }
        domainSteps    = if (Test-Path $steps) { Get-Content $steps -Raw } else { $null }
        safety         = [ordered]@{
            readOnlyMarker         = if ($summary) { (Get-JsonValue $summary 'ReadOnly') -eq $true } else { $null }
            executionAllowedMarker = if ($plan) { (Get-JsonValue $plan 'ExecutionAllowed') -eq $false } else { $null }
        }
        files          = @(Get-ChildItem $p -File | Where-Object { $_.Name -ne 'run-status.json' -and $_.Extension -notin @('.lock', '.tmp') } | Sort-Object Name | ForEach-Object { [ordered]@{ name = $_.Name; size = $_.Length } })
    }
}

function Get-RunLog {
    param([string]$Root, [string]$Id, [long]$Offset = 0)
    $p = Get-ToolkitPath $Root output $Id
    $log = Join-Path $p 'run.log'
    $err = Join-Path $p 'run.err.log'
    $text = ''
    $next = $Offset
    if (Test-Path $log) {
        $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
        try {
            if ($Offset -lt $fs.Length) {
                $fs.Seek($Offset, 'Begin') | Out-Null
                $buf = [byte[]]::new([Math]::Min($fs.Length - $Offset, 1MB))
                $n = $fs.Read($buf, 0, $buf.Length)
                $text = [Text.Encoding]::UTF8.GetString($buf, 0, $n)
                $next = $Offset + $n
            }
        }
        finally { $fs.Dispose() }
    }
    [ordered]@{
        text   = $text -replace '\x1b\[[0-9;]*m', ''
        offset = $next
        errors = if (Test-Path $err) { (Get-Content $err -Raw) -replace '\x1b\[[0-9;]*m', '' } else { $null }
        status = (Get-RunStatus $p).Status
    }
}

function Start-AssessmentRun {
    # Starts the assessment in a separate pwsh process so sign-in prompts, long calls and failures never
    # block the web server. Output goes to output/<run>/run.log.
    param([string]$Root, [string]$ConfigName, [ValidateSet('Assess', 'Plan', 'Licensing')][string]$Mode)
    $cfgPath = Get-ToolkitPath $Root config $ConfigName
    if (!(Test-Path $cfgPath)) { throw [ArgumentException]::new("Config not found: $ConfigName") }
    $cfg = Read-JsonFile $cfgPath
    $problems = @(Test-AssessmentConfigSafety $cfg -Mode $Mode)
    if ($problems.Count) { throw [ArgumentException]::new("Config is not ready for a $Mode run: " + ($problems -join ' ')) }
    # The web server handles requests on several threads. The check for a running assessment and the
    # reservation of the new run must happen as one step, so they run under a process-wide named mutex.
    $lock = [Threading.Mutex]::new($false, 'ACS-TPE-WebUI-StartRun')
    $owned = $false
    try {
        try { $owned = $lock.WaitOne([TimeSpan]::FromSeconds(30)) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (!$owned) { throw [ArgumentException]::new('Another assessment is being started. Try again in a moment.') }

        $running = @(Get-RunList $Root | Where-Object status -EQ 'Running')
        if ($running.Count) { throw [ArgumentException]::new("Run $($running[0].id) is still running. Wait for it to finish.") }

        $out = New-RunDirectory $Root (Get-Date -Format 'yyyyMMdd-HHmmss')
        $id = Split-Path $out -Leaf
        Hide-ConfigSecret $cfg | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $out 'config-used.json') -Encoding utf8
        # Written before the child starts; from then on the child updates the status file (with its PID).
        [ordered]@{ RunId = $id; Status = 'Running'; Mode = $Mode; ConfigName = $ConfigName; StartedAtUtc = (Get-Date).ToUniversalTime().ToString('o'); Pid = $null } |
            ConvertTo-Json | Set-Content (Join-Path $out 'run-status.json') -Encoding utf8
    }
    finally {
        if ($owned) { $lock.ReleaseMutex() }
        $lock.Dispose()
    }
    $runner = Join-Path $Root 'web/Start-AssessmentRun.ps1'
    $argList = @('-NoProfile', '-File', $runner, '-ConfigPath', $cfgPath, '-Mode', $Mode, '-OutputPath', $out, '-ConfigName', $ConfigName) |
        ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }
    $null = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argList -WorkingDirectory $Root -PassThru `
        -RedirectStandardOutput (Join-Path $out 'run.log') -RedirectStandardError (Join-Path $out 'run.err.log')
    $id
}

function New-RunDirectory {
    # Creates a new, empty run folder. If the name is taken (two runs in the same second), a -2, -3 …
    # suffix is added. New-Item without -Force fails on an existing folder, so a folder is never reused.
    param([string]$Root, [string]$BaseName)
    for ($i = 1; $i -le 50; $i++) {
        $name = if ($i -eq 1) { $BaseName } else { "$BaseName-$i" }
        $path = Get-ToolkitPath $Root output $name
        if (Test-Path $path) { continue }
        try { New-Item -ItemType Directory -Path $path -ErrorAction Stop | Out-Null; return $path }
        catch [IO.IOException] { continue }
    }
    throw "Could not create a unique run folder for $BaseName."
}

function Test-MigrationInput {
    param([string]$Root, [string]$Json)
    Assert-TpeProvisioningInput -Json $Json -SchemaPath (Join-Path $Root 'schema/tpe-provisioning-input.schema.json')
    [ordered]@{
        sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Json)))
    }
}

function Get-MigrationOverview {
    param([string]$Root)
    $templates = foreach ($name in 'tpe-provisioning-input.acs-teams-only.sample.json', 'tpe-provisioning-input.sample.json') {
        [ordered]@{ name = $name; input = Get-Content (Get-ToolkitPath $Root templates $name) -Raw }
    }
    [ordered]@{
        templates = @($templates)
        runs = @(Get-RunList $Root | Where-Object kind -EQ 'Migration')
        assessments = @(Get-RunList $Root | Where-Object {
            $_.kind -ne 'Migration' -and $_.status -eq 'Succeeded' -and !$_.demo -and $_.mode -ne 'Licensing' -and
            (Test-Path (Join-Path (Get-ToolkitPath $Root output $_.id) 'Assessment-Summary.json'))
        })
    }
}

function New-MigrationDraftFromAssessment {
    param([string]$Root, [string]$Id)
    $dir = Get-ToolkitPath $Root output $Id
    $status = Get-RunStatus $dir
    $summary = Read-JsonFile (Join-Path $dir 'Assessment-Summary.json')
    if (!$summary -or $status.Status -ne 'Succeeded' -or (Get-JsonValue $status 'Kind') -eq 'Migration' -or
        (Get-JsonValue $status 'Demo') -eq $true -or (Get-JsonValue $status 'Mode') -eq 'Licensing' -or
        (Get-JsonValue $summary 'ReadOnly') -ne $true) {
        throw [ArgumentException]::new('Choose a completed, non-demo assessment with read-only evidence.')
    }
    $cfg = Read-JsonFile (Join-Path $dir 'config-used.json')
    $raw = Read-JsonFile (Join-Path $dir 'Assessment-Raw.json')
    $report = Read-JsonFile (Join-Path $dir 'Readiness-Report.json')
    $plan = Read-JsonFile (Join-Path $dir 'Migration-Plan.json')
    $warnings = [Collections.Generic.List[string]]::new()
    if (!$cfg) { $warnings.Add('No saved configuration snapshot exists. Missing settings are left blank; the current configuration is not substituted.') }
    $tenant = ''
    foreach ($candidate in @((Get-JsonValue $cfg 'TenantId'), (Get-JsonValue $plan 'TenantId'), (Get-JsonValue $report 'TenantId'))) {
        if ($candidate) {
            if ($tenant -and $tenant -ne $candidate) { throw [ArgumentException]::new('Assessment evidence contains conflicting tenant IDs. Review the saved evidence.') }
            $tenant = [string]$candidate
        }
    }
    $acs = Get-JsonValue $cfg 'ACS'
    $tpe = Get-JsonValue $cfg 'Tpe'
    $d365 = (Get-JsonValue $summary 'D365Enabled') -eq $true
    $appId = [string](Get-JsonValue $tpe 'ApplicationId')
    $acsId = [string](Get-JsonValue $acs 'ImmutableResourceId')
    if (!$acsId) { $acsId = [string](Get-JsonValue $tpe 'AcsImmutableResourceId') }
    $endpoint = [string](Get-JsonValue (Get-JsonValue $raw 'ACS') 'Endpoint')
    if (!$endpoint) {
        foreach ($part in ([string](Get-JsonValue $acs 'ConnectionString')).Split(';')) {
            $pair = $part -split '=', 2
            if ($pair.Count -eq 2 -and $pair[0].Trim() -ieq 'endpoint') { $endpoint = $pair[1].Trim() }
        }
    }
    $rows = @(Get-JsonValue $plan 'Waves' | Where-Object { $null -ne $_ })
    if (!$rows.Count) {
        $reconciliation = Read-CsvFile (Join-Path $dir 'Number-Reconciliation.csv')
        $rows = @($reconciliation | Where-Object { $null -ne $_ })
    }
    if (!$rows.Count) { throw [ArgumentException]::new('This assessment has no collected numbers to import.') }
    $teamsStatus = Read-CsvFile (Join-Path $dir 'Teams-Readiness-Status.csv')
    $accountScan = @($teamsStatus | Where-Object { $_.Dataset -eq 'ResourceAccounts' -and [string]$_.Succeeded -eq 'True' }).Count -gt 0
    $accountFile = Join-Path $dir 'Teams-ResourceAccounts.json'
    $accountScan = $accountScan -and (Test-Path $accountFile -PathType Leaf)
    $accountInventory = if ($accountScan) { Get-Content $accountFile -Raw | ConvertFrom-Json -AsHashtable -NoEnumerate } else { $null }
    $accountScan = $accountScan -and $accountInventory -is [array]
    $accounts = if ($accountScan) { $accountInventory } else { @() }
    if (!$accountScan) { $warnings.Add('Resource Account inventory was not successfully collected; account operations must be selected manually.') }
    $seen = @{}
    $resourceAccounts = foreach ($row in $rows) {
        $number = [string](Get-JsonValue $row 'PhoneNumber')
        if (!$number -or $seen.ContainsKey($number)) { throw [ArgumentException]::new('Assessment contains missing or duplicate phone numbers. Review the evidence before import.') }
        $seen[$number] = $true
        $upn = [string](Get-JsonValue $row 'TargetResourceAccountUPN')
        if (!$upn) {
            $domain = [string](Get-JsonValue (Get-JsonValue $cfg 'Migration') 'ResourceAccountDomain')
            if ($domain) { $upn = Get-TargetResourceAccountUpn -PhoneNumber $number -Config $cfg }
        }
        $matches = @($accounts | Where-Object { $_ -and (Get-JsonValue $_ 'UserPrincipalName') -eq $upn })
        if ($matches.Count -gt 1) { throw [ArgumentException]::new("Assessment has ambiguous Resource Account matches for $upn.") }
        $existing = if ($matches.Count) { $matches[0] } else { $null }
        $objectId = Get-JsonValue $existing 'ObjectId'
        $operation = if ($existing -and $objectId) { 'Reuse' } elseif ($accountScan -and !$existing) { 'Create' } else { '' }
        $target = [string](Get-JsonValue $row 'TargetModel')
        $numberType = switch ($target) {
            'Teams Direct Routing' { 'DirectRouting' }
            'Teams Calling Plan' { 'CallingPlan' }
            'Teams Operator Connect' { 'OperatorConnect' }
            default { ''; $warnings.Add("$number has an unknown target model; select Phone number type manually.") }
        }
        foreach ($field in 'Blockers', 'BlockingIssue', 'ExistingTeamsAssignment') {
            $issue = Get-JsonValue $row $field
            if ($issue) { $warnings.Add("${number}: $field - $issue") }
        }
        [ordered]@{
            userPrincipalName = $upn
            displayName = [string](Get-JsonValue $existing 'DisplayName')
            objectId = $objectId; operation = $operation; applicationId = $appId; acsImmutableResourceId = $acsId
            license = [ordered]@{ resourceAccountSku = 'PHONESYSTEM_VIRTUALUSER'; assignmentMode = 'ValidateOnly'; outboundCallingPlanSku = $null }
            phoneAssignment = [ordered]@{
                phoneNumber = $number; phoneNumberType = $numberType; assignmentMode = 'ValidateOnly'
                emergencyLocationId = $null; voiceRoutingPolicy = $null
            }
            d365Binding = if ($d365) {
                [ordered]@{
                    environmentUrl = [string](Get-JsonValue (Get-JsonValue $cfg 'D365') 'EnvironmentUrl')
                    phoneNumberRecordId = [string](Get-JsonValue $row 'D365RecordId')
                    workstreamId = $null; queueId = $null; bindingMode = 'ValidateOnly'
                }
            } else { $null }
        }
    }
    $warnings.Add('Imported data is historical, not live readiness or approval. Confirm identities, operations, number ownership, policies, emergency locations, licenses and D365 bindings.')
    $blockerCount = Get-JsonValue $summary 'Blockers'
    if ($blockerCount) { $warnings.Add("Assessment recorded $blockerCount blockers. Review all source assessment findings, including domain and numbering gates.") }
    foreach ($block in @(Get-JsonValue $report 'Blockers')) {
        $issue = Get-JsonValue $block 'Issue'
        if ($issue) { $warnings.Add([string]$issue) }
    }
    $draft = [ordered]@{
        schemaVersion = '1.0'; tenantId = $tenant
        workloadMode = if ($d365) { 'ACS-D365-Teams' } else { 'ACS-Teams-Only' }
        changeApproval = [ordered]@{
            planId = [string](Get-JsonValue $plan 'PlanId'); status = ''; approvedBy = ''; approvedAtUtc = ''; changeReference = ''; expiresAtUtc = $null
        }
        application = [ordered]@{ applicationId = $appId; displayName = ''; applicationType = ''; owner = $null; notes = "Draft sourced from assessment $Id. Historical evidence requires review; not change approval." }
        acs = [ordered]@{
            endpoint = $endpoint; immutableResourceId = $acsId
            azureResourceId = Get-JsonValue $acs 'AzureResourceId'; subscriptionId = Get-JsonValue $acs 'SubscriptionId'
            teamsExtensionAccessAssignment = [ordered]@{ mode = 'ValidateOnly'; apiVersion = '2025-06-30' }
        }
        resourceAccounts = @($resourceAccounts)
        eventGrid = [ordered]@{
            deliveryMode = [string](Get-JsonValue $tpe 'IncomingCallDelivery'); subscriptionMode = 'ValidateExisting'
            subscriptionName = Get-JsonValue $tpe 'EventGridSubscriptionName'
            eventTypes = @('Microsoft.Communication.IncomingCall')
            endpoint = [ordered]@{ url = [string](Get-JsonValue $tpe 'EventGridEndpoint'); endpointType = ''; deadLetterStorageResourceId = $null }
            filters = [ordered]@{ subjectBeginsWith = $null; subjectEndsWith = $null; advancedFilters = @() }
            retryPolicy = [ordered]@{ maxDeliveryAttempts = 10; eventTimeToLiveMinutes = 1440 }
            validation = [ordered]@{ requireEndpointHandshake = $true; requireIncomingCallTest = $true; expectedHttpSuccessCodes = @(200, 202) }
        }
    }
    $missing = [Collections.Generic.List[string]]::new()
    function Find-MissingDraftValues($Value, [string]$Path) {
        if ($Value -is [Collections.IDictionary]) {
            foreach ($key in $Value.Keys) { Find-MissingDraftValues $Value[$key] $(if ($Path) { "$Path.$key" } else { $key }) }
        }
        elseif ($Value -is [array]) {
            for ($i = 0; $i -lt $Value.Count; $i++) { Find-MissingDraftValues $Value[$i] "$Path[$i]" }
        }
        elseif ($Value -is [string] -and [string]::IsNullOrWhiteSpace($Value)) { $missing.Add($Path) }
    }
    Find-MissingDraftValues $draft ''
    [ordered]@{
        source = [ordered]@{ id = $Id; started = Get-JsonValue $status 'StartedAtUtc'; scenario = Get-JsonValue $summary 'AssessmentScenario' }
        input = $draft | ConvertTo-Json -Depth 20
        warnings = @($warnings); missingFields = @($missing)
    }
}

function Start-MigrationRun {
    param(
        [string]$Root, [string]$Json,
        [ValidateSet('Preview', 'WhatIf', 'Execute')][string]$Mode,
        [string]$PreviewId, [string]$ExpectedHash, [string]$Confirmation
    )
    $lock = [Threading.Mutex]::new($false, 'ACS-TPE-WebUI-StartRun')
    $owned = $false
    $out = $null
    try {
        try { $owned = $lock.WaitOne([TimeSpan]::FromSeconds(30)) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (!$owned) { throw [ArgumentException]::new('Another run is being started. Try again in a moment.') }
        $runs = @(Get-RunList $Root)
        $running = @($runs | Where-Object status -EQ 'Running')
        if ($running.Count) { throw [ArgumentException]::new("Run $($running[0].id) is still running. Wait for it to finish.") }
        if ($Mode -eq 'Execute') {
            if (!$PreviewId -or !$ExpectedHash) { throw [ArgumentException]::new('A successful preview and its exact input hash are required.') }
            $previewPath = Get-ToolkitPath $Root output $PreviewId
            $preview = Get-RunStatus $previewPath
            $audit = Read-JsonFile (Join-Path $previewPath 'Teams-TPE-Provisioning-Audit.json')
            if ((Get-JsonValue $preview 'Kind') -ne 'Migration' -or $preview.Status -ne 'Succeeded' -or
                (Get-JsonValue $preview 'Mode') -ne 'Preview' -or !$audit -or $audit.RunMode -ne 'Preview' -or $audit.Executed -ne $false) {
                throw [ArgumentException]::new('Execution requires a successful migration preview with audit evidence.')
            }
            if (@($runs | Where-Object { $_.mode -eq 'Execute' -and $_.previewId -eq $PreviewId }).Count) {
                throw [ArgumentException]::new('This preview has already been used for execution. Inspect live state and run a new preview before retrying.')
            }
            $source = Join-Path $previewPath 'tpe-provisioning-input.json'
            $hash = (Get-FileHash $source -Algorithm SHA256).Hash
            if ($hash -ne $ExpectedHash -or $hash -ne $preview.InputSha256 -or $hash -ne $audit.InputSha256) {
                throw [ArgumentException]::new('Preview input hash mismatch. Run a new preview and obtain approval for its exact hash.')
            }
            $Json = [IO.File]::ReadAllText($source)
        }
        $validation = Test-MigrationInput $Root $Json
        if ($Mode -eq 'Execute' -and $validation.sha256 -ne $ExpectedHash) {
            throw [ArgumentException]::new('Preview input changed while being read. Run a new preview.')
        }
        $spec = $Json | ConvertFrom-Json -AsHashtable
        if ($Mode -eq 'Execute' -and $Confirmation -cne "EXECUTE $($spec.tenantId)") {
            throw [ArgumentException]::new('Type EXECUTE followed by the exact tenant ID to confirm tenant changes.')
        }
        $out = New-RunDirectory $Root ('migration-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        $id = Split-Path $out -Leaf
        [IO.File]::WriteAllText((Join-Path $out 'tpe-provisioning-input.json'), $Json, [Text.UTF8Encoding]::new($false))
        $status = [ordered]@{
            RunId = $id; Kind = 'Migration'; Status = 'Running'; Mode = $Mode; Pid = $null
            StartedAtUtc = [datetime]::UtcNow.ToString('o'); InputSha256 = $validation.sha256
            TenantId = $spec.tenantId; PreviewId = $PreviewId
        }
        $status | ConvertTo-Json | Set-Content (Join-Path $out 'run-status.json') -Encoding utf8
        $runner = Join-Path $Root 'web/Start-MigrationRun.ps1'
        $argsList = @('-NoProfile', '-NonInteractive', '-File', $runner, '-OutputPath', $out, '-Mode', $Mode) |
            ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }
        $null = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argsList -WorkingDirectory $Root -PassThru `
            -RedirectStandardOutput (Join-Path $out 'run.log') -RedirectStandardError (Join-Path $out 'run.err.log')
        $id
    }
    catch {
        if ($out -and (Test-Path (Join-Path $out 'run-status.json'))) {
            $status.Status = 'Failed'
            $status.Error = $_.Exception.Message
            $status | ConvertTo-Json | Set-Content (Join-Path $out 'run-status.json') -Encoding utf8
        }
        throw
    }
    finally {
        if ($owned) { $lock.ReleaseMutex() }
        $lock.Dispose()
    }
}

function Start-RollbackRun {
    param(
        [string]$Root, [string]$SourceRunId,
        [ValidateSet('RollbackPreview', 'RollbackExecute')][string]$Mode,
        [string]$PreviewId, [string]$ExpectedHash, [string]$Confirmation
    )
    $lock = [Threading.Mutex]::new($false, 'ACS-TPE-WebUI-StartRun')
    $owned = $false
    $out = $null
    try {
        try { $owned = $lock.WaitOne([TimeSpan]::FromSeconds(30)) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (!$owned) { throw [ArgumentException]::new('Another run is being started. Try again in a moment.') }
        $runs = @(Get-RunList $Root)
        if (@($runs | Where-Object status -EQ 'Running').Count) { throw [ArgumentException]::new('Another run is still running. Wait for it to finish.') }
        $sourcePath = Get-ToolkitPath $Root output $SourceRunId
        $source = Get-RunStatus $sourcePath
        $journalPath = Join-Path $sourcePath 'Teams-TPE-Change-Journal.json'
        if ((Get-JsonValue $source 'Kind') -ne 'Migration' -or (Get-JsonValue $source 'Mode') -ne 'Execute' -or
            !(Test-Path $journalPath -PathType Leaf)) {
            throw [ArgumentException]::new('Rollback requires an execution run with a change journal. Older runs require manual recovery.')
        }
        $journal = Read-JsonFile $journalPath
        $sourceHash = (Get-FileHash $journalPath -Algorithm SHA256).Hash
        if (!$journal -or $journal.TenantId -ne $source.TenantId -or $journal.InputSha256 -ne $source.InputSha256) {
            throw [ArgumentException]::new('The change journal does not match the execution tenant and input hash.')
        }
        $approvedBytes = $null
        if ($Mode -eq 'RollbackExecute') {
            if (!$PreviewId -or !$ExpectedHash) { throw [ArgumentException]::new('A successful rollback preview and its hash are required.') }
            $previewPath = Get-ToolkitPath $Root output $PreviewId
            $previewStatus = Get-RunStatus $previewPath
            $planPath = Join-Path $previewPath 'Rollback-Preview.json'
            if ((Get-JsonValue $previewStatus 'Kind') -ne 'Migration' -or $previewStatus.Status -ne 'Succeeded' -or
                (Get-JsonValue $previewStatus 'Mode') -ne 'RollbackPreview' -or (Get-JsonValue $previewStatus 'SourceRunId') -ne $SourceRunId -or
                !(Test-Path $planPath -PathType Leaf)) { throw [ArgumentException]::new('Choose a successful rollback preview for this execution run.') }
            if (@($runs | Where-Object { $_.mode -eq 'RollbackExecute' -and $_.previewId -eq $PreviewId }).Count) {
                throw [ArgumentException]::new('This rollback preview has already been used. Create a fresh preview to resume safely.')
            }
            $approvedBytes = [IO.File]::ReadAllBytes($planPath)
            $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($approvedBytes))
            $plan = [Text.Encoding]::UTF8.GetString($approvedBytes).TrimStart([char]0xFEFF) | ConvertFrom-Json -AsHashtable
            if ($hash -ne $ExpectedHash -or $plan.SourceJournalSha256 -ne $sourceHash -or $plan.TenantId -ne $source.TenantId -or
                $plan.JournalId -ne $journal.JournalId -or $previewStatus.SourceJournalSha256 -ne $sourceHash) {
                throw [ArgumentException]::new('Rollback preview or source journal changed. Create a fresh rollback preview.')
            }
            if (!@($plan.Entries | Where-Object Status -EQ 'Ready').Count) { throw [ArgumentException]::new('This preview contains no eligible automatic restorations.') }
            if ($Confirmation -cne "ROLLBACK $($source.TenantId)") { throw [ArgumentException]::new('Type ROLLBACK followed by the exact tenant ID to confirm restoration.') }
        }
        $out = New-RunDirectory $Root ('rollback-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        $id = Split-Path $out -Leaf
        if ($approvedBytes) { [IO.File]::WriteAllBytes((Join-Path $out 'rollback-preview-approved.json'), $approvedBytes) }
        $status = [ordered]@{
            RunId = $id; Kind = 'Migration'; Status = 'Running'; Mode = $Mode; Pid = $null
            StartedAtUtc = [datetime]::UtcNow.ToString('o'); TenantId = $source.TenantId
            InputSha256 = $source.InputSha256; SourceRunId = $SourceRunId; SourceJournalSha256 = $sourceHash
            PreviewId = $PreviewId; PreviewSha256 = $ExpectedHash
        }
        $status | ConvertTo-Json | Set-Content (Join-Path $out 'run-status.json') -Encoding utf8
        $argsList = @('-NoProfile', '-NonInteractive', '-File', (Join-Path $Root 'web\Start-RollbackRun.ps1'), '-OutputPath', $out) |
            ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }
        $null = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argsList -WorkingDirectory $Root -PassThru `
            -RedirectStandardOutput (Join-Path $out 'run.log') -RedirectStandardError (Join-Path $out 'run.err.log')
        $id
    }
    catch {
        if ($out -and (Test-Path (Join-Path $out 'run-status.json'))) {
            $status.Status = 'Failed'; $status.Error = $_.Exception.Message
            $status | ConvertTo-Json | Set-Content (Join-Path $out 'run-status.json') -Encoding utf8
        }
        throw
    }
    finally { if ($owned) { $lock.ReleaseMutex() }; $lock.Dispose() }
}

function Get-RunFile {
    param([string]$Root, [string]$Id, [string]$Name)
    $dir = Get-ToolkitPath $Root output $Id
    if (!(Test-Path $dir -PathType Container) -or $Name -eq 'run-status.json' -or [IO.Path]::GetExtension($Name) -in @('.lock', '.tmp')) { return $null }
    # Only names that actually exist in the run folder are served; no path is built from the request.
    Get-ChildItem $dir -File | Where-Object Name -CEQ $Name | Select-Object -First 1
}

function ConvertFrom-RequestBody {
    param([string]$Body)
    if ([string]::IsNullOrWhiteSpace($Body)) { return [ordered]@{} }
    try { $Body | ConvertFrom-Json -AsHashtable } catch { throw [ArgumentException]::new('Request body is not valid JSON.') }
}

function New-DemoRun {
    param([string]$Root)
    $out = New-RunDirectory $Root ('demo-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $id = Split-Path $out -Leaf
    $exe = (Get-Process -Id $PID).Path
    $o = & $exe -NoProfile -File (Join-Path $Root 'tools/New-DemoAssessment.ps1') -OutputPath $out 2>&1
    if ($LASTEXITCODE) { throw "Demo generation failed: $($o -join "`n")" }
    $id
}

#endregion

Export-ModuleMember -Function Get-ToolkitPath, Get-ConfigList, Get-ConfigDetail, New-ConfigFromTemplate, Save-Config, Get-RunList, Get-RunDetail, Get-RunLog, Start-AssessmentRun, New-DemoRun, Get-RunFile, ConvertFrom-RequestBody, Test-MigrationInput, Get-MigrationOverview, Start-MigrationRun, Start-RollbackRun, New-MigrationDraftFromAssessment
