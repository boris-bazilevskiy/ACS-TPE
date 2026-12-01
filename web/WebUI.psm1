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

function Read-CsvFile([string]$Path) {
    if (!(Test-Path $Path)) { return $null }
    , @(Import-Csv $Path)
}

#region Configs

function Hide-ConfigSecret {
    param([System.Collections.IDictionary]$Config)
    $c = $Config | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable
    if ($c.Contains('ACS') -and $c.ACS -and $c.ACS.Contains('ConnectionString') -and $c.ACS.ConnectionString) {
        $c.ACS.ConnectionString = [regex]::Replace([string]$c.ACS.ConnectionString, '(?i)(accesskey=)[^;]*', {
                param($m) if ($m.Value -match '(?i)accesskey=(REPLACE_ME)?$') { $m.Value } else { $m.Groups[1].Value + $script:SecretMask }
            })
    }
    $c
}

function Get-ConfigScenario([System.Collections.IDictionary]$Config) {
    if ($Config.Contains('D365') -and $Config.D365 -and $Config.D365.Enabled) { 'ACS + D365 Contact Center → Teams' } else { 'ACS → Teams only' }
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
                tenantId = $c.TenantId
                customer = if ($c.Contains('Assessment') -and $c.Assessment) { $c.Assessment.CustomerName } else { $null }
                modified = $_.LastWriteTimeUtc.ToString('o')
                problems = @(Test-AssessmentConfigSafety $c)
            }
        })
    [ordered]@{ templates = $templates; configs = $configs }
}

function Get-ConfigDetail {
    param([string]$Root, [string]$Name)
    $path = Get-ToolkitPath $Root config $Name
    if (!(Test-Path $path)) { return $null }
    $c = Read-JsonFile $path
    [ordered]@{ name = $Name; config = (Hide-ConfigSecret $c); problems = @(Test-AssessmentConfigSafety $c) }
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
    if ($Config.Contains('ACS') -and $Config.ACS -and ([string]$Config.ACS.ConnectionString).Contains($script:SecretMask)) {
        $oldKey = [regex]::Match([string]$existing.ACS.ConnectionString, '(?i)accesskey=([^;]*)').Groups[1].Value
        $Config.ACS.ConnectionString = ([string]$Config.ACS.ConnectionString).Replace($script:SecretMask, $oldKey)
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
    if (!$s) {
        # Runs started from the command line have no status file.
        $done = Test-Path (Join-Path $RunPath 'Assessment-Summary.json')
        return [ordered]@{ Status = $(if ($done) { 'Succeeded' } else { 'Incomplete' }); Source = 'CLI' }
    }
    if ($s.Status -eq 'Running' -and $s.Pid) {
        $p = Get-Process -Id ([int]$s.Pid) -ErrorAction SilentlyContinue
        if (!$p -or $p.HasExited) { $s.Status = 'Interrupted' }
    }
    $s
}

function Get-RunList {
    param([string]$Root)
    $dir = Get-ToolkitPath $Root output
    @(Get-ChildItem $dir -Directory | Where-Object Name -Match $script:NamePattern | Sort-Object CreationTimeUtc -Descending | ForEach-Object {
            $sum = Read-JsonFile (Join-Path $_.FullName 'Assessment-Summary.json')
            $st = Get-RunStatus $_.FullName
            [ordered]@{
                id        = $_.Name
                status    = $st.Status
                demo      = [bool]($st.Contains('Demo') -and $st.Demo)
                config    = if ($st.Contains('ConfigName')) { $st.ConfigName } else { $null }
                started   = if ($st.Contains('StartedAtUtc')) { $st.StartedAtUtc } else { $_.CreationTimeUtc.ToString('o') }
                scenario  = if ($sum) { $sum.AssessmentScenario } else { $null }
                numbers   = if ($sum) { [int]$sum.DirectOffer + [int]$sum.DirectRouting + [int]$sum.Unknown } else { $null }
                blockers  = if ($sum) { $sum.Blockers } else { $null }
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
        reconciliation = Read-CsvFile (Join-Path $p 'Number-Reconciliation.csv')
        domains        = Read-CsvFile (Join-Path $p 'Domain-And-FQDN-Readiness.csv')
        teamsStatus    = Read-CsvFile (Join-Path $p 'Teams-Readiness-Status.csv')
        d365Status     = Read-CsvFile (Join-Path $p 'D365-Topology-Status.csv')
        license        = Read-JsonFile (Join-Path $p 'Teams-RA-License-Capacity.json')
        porting        = Read-CsvFile (Join-Path $p 'DirectOffer-Porting-Package.csv')
        domainSteps    = if (Test-Path $steps) { Get-Content $steps -Raw } else { $null }
        safety         = [ordered]@{
            readOnlyMarker         = if ($summary) { $summary.ReadOnly -eq $true } else { $null }
            executionAllowedMarker = if ($plan) { $plan.ExecutionAllowed -eq $false } else { $null }
        }
        files          = @(Get-ChildItem $p -File | Where-Object Name -NotIn 'run-status.json' | Sort-Object Name | ForEach-Object { [ordered]@{ name = $_.Name; size = $_.Length } })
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
    param([string]$Root, [string]$ConfigName, [ValidateSet('Assess', 'Plan')][string]$Mode)
    $cfgPath = Get-ToolkitPath $Root config $ConfigName
    if (!(Test-Path $cfgPath)) { throw [ArgumentException]::new("Config not found: $ConfigName") }
    $cfg = Read-JsonFile $cfgPath
    $problems = @(Test-AssessmentConfigSafety $cfg)
    if ($problems.Count) { throw [ArgumentException]::new('Config is not ready: ' + ($problems -join ' ')) }
    $running = @(Get-RunList $Root | Where-Object status -EQ 'Running')
    if ($running.Count) { throw [ArgumentException]::new("Assessment $($running[0].id) is still running. Wait for it to finish.") }

    $id = Get-Date -Format 'yyyyMMdd-HHmmss'
    $out = Get-ToolkitPath $Root output $id
    New-Item -ItemType Directory -Force $out | Out-Null
    Hide-ConfigSecret $cfg | ConvertTo-Json -Depth 20 | Set-Content (Join-Path $out 'config-used.json') -Encoding utf8
    # Written before the child starts; from then on only the child updates the status file (with its PID).
    [ordered]@{ RunId = $id; Status = 'Running'; Mode = $Mode; ConfigName = $ConfigName; StartedAtUtc = (Get-Date).ToUniversalTime().ToString('o'); Pid = $null } |
        ConvertTo-Json | Set-Content (Join-Path $out 'run-status.json') -Encoding utf8
    $runner = Join-Path $Root 'web/Start-AssessmentRun.ps1'
    $argList = @('-NoProfile', '-File', $runner, '-ConfigPath', $cfgPath, '-Mode', $Mode, '-OutputPath', $out, '-ConfigName', $ConfigName) |
        ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }
    $null = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList $argList -WorkingDirectory $Root -PassThru `
        -RedirectStandardOutput (Join-Path $out 'run.log') -RedirectStandardError (Join-Path $out 'run.err.log')
    $id
}

function Get-RunFile {
    param([string]$Root, [string]$Id, [string]$Name)
    $dir = Get-ToolkitPath $Root output $Id
    if (!(Test-Path $dir -PathType Container) -or $Name -eq 'run-status.json') { return $null }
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
    $id = 'demo-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    $out = Get-ToolkitPath $Root output $id
    $exe = (Get-Process -Id $PID).Path
    $o = & $exe -NoProfile -File (Join-Path $Root 'tools/New-DemoAssessment.ps1') -OutputPath $out 2>&1
    if ($LASTEXITCODE) { throw "Demo generation failed: $($o -join "`n")" }
    $id
}

#endregion

Export-ModuleMember -Function Get-ToolkitPath, Get-ConfigList, Get-ConfigDetail, New-ConfigFromTemplate, Save-Config, Get-RunList, Get-RunDetail, Get-RunLog, Start-AssessmentRun, New-DemoRun, Get-RunFile, ConvertFrom-RequestBody
