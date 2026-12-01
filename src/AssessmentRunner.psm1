Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Orchestrates the full read-only assessment. Used by Invoke-MigrationAssessment.ps1 (CLI) and by the
# local web UI runner, so both produce identical evidence in the same output folder layout.

$script:SafetyFlags = @(
    @{ Section = 'Assessment'; Key = 'ReadOnly'; Expected = $true }
    @{ Section = 'Migration'; Key = 'AllowExecution'; Expected = $false }
    @{ Section = 'Porting'; Key = 'ReleaseFromACSBeforeMove'; Expected = $false }
)

function Test-AssessmentConfigSafety {
    # Returns a list of problems with the read-only safety flags. An empty list means the config is safe to assess.
    param([hashtable]$Config)
    $problems = @()
    foreach ($f in $script:SafetyFlags) {
        $section = if ($Config.ContainsKey($f.Section)) { $Config[$f.Section] } else { $null }
        $value = if ($section -is [System.Collections.IDictionary] -and $section.Contains($f.Key)) { $section[$f.Key] } else { $null }
        if ($null -eq $value -or [bool]$value -ne $f.Expected) {
            $problems += "$($f.Section).$($f.Key) must be $($f.Expected.ToString().ToLowerInvariant()) (found: $(if ($null -eq $value) { 'missing' } else { $value }))."
        }
    }
    foreach ($k in @('TenantId')) { if (!$Config.ContainsKey($k) -or [string]::IsNullOrWhiteSpace([string]$Config[$k])) { $problems += "$k is required." } }
    if (!$Config.ContainsKey('ACS') -or !$Config.ACS -or [string]::IsNullOrWhiteSpace([string]$Config.ACS.ConnectionString)) { $problems += 'ACS.ConnectionString is required.' }
    elseif ($Config.ACS.ConnectionString -match 'accesskey=REPLACE_ME') { $problems += 'ACS.ConnectionString still contains the REPLACE_ME placeholder.' }
    $problems
}

function Invoke-FullAssessment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [ValidateSet('Assess', 'Plan')][string]$Mode = 'Assess',
        [Parameter(Mandatory)][string]$OutputPath,
        [switch]$SkipConnect
    )
    $problems = @(Test-AssessmentConfigSafety $Config)
    if ($problems.Count) { throw "Assessment config failed safety checks:`n - " + ($problems -join "`n - ") }
    New-Item -ItemType Directory -Force $OutputPath | Out-Null

    $assessment = Invoke-ACSContactCenterAssessment -Config $Config -Mode $Mode -OutputPath $OutputPath -SkipConnect:$SkipConnect
    Write-Host 'Collecting D365 topology...'
    $d365 = Get-D365Topology -Config $Config -OutputPath $OutputPath
    $teams = Get-TeamsReadiness -Config $Config -OutputPath $OutputPath
    # Assess = inventory and readiness only. Plan = the same, plus Migration-Plan.csv/.json.
    $plan = $null
    if ($Mode -eq 'Plan') {
        Write-Host 'Building migration plan...'
        $plan = New-MigrationPlan -Config $Config -OutputPath $OutputPath -D365Topology $d365 -TeamsReadiness $teams `
            -Reconciliation $assessment.Reconciliation -DomainReadiness $assessment.DomainReadiness
        Write-Host "Extended assessment and migration plan complete: $OutputPath"
    }
    else {
        Write-Host "Assessment complete (mode Assess, no migration plan): $OutputPath"
    }
    [pscustomobject]@{ Assessment = $assessment; D365Topology = $d365; TeamsReadiness = $teams; Plan = $plan; OutputPath = $OutputPath }
}

Export-ModuleMember -Function Invoke-FullAssessment, Test-AssessmentConfigSafety
