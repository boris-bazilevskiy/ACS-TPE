Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-ObjValue {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { $p.Value } else { $null }
}

function Normalize-PhoneNumber {
    param([string]$Number)
    if (!$Number) { return $null }
    $n = $Number -replace '[^0-9+]', ''
    if ($n.StartsWith('00')) { $n = '+' + $n.Substring(2) }
    if (!$n.StartsWith('+')) { $n = '+' + ($n -replace '[^0-9]', '') }
    $n
}

function Parse-ACSConnectionString {
    param([string]$ConnectionString)
    $v = @{}
    foreach ($p in $ConnectionString.Split(';')) {
        $kv = $p -split '=', 2
        if ($kv.Count -eq 2) { $v[$kv[0].Trim().ToLowerInvariant()] = $kv[1].Trim() }
    }
    if (!$v.endpoint -or !$v.accesskey) { throw 'ACS connection string must contain endpoint and accesskey.' }
    [pscustomobject]@{
        Endpoint  = $v.endpoint.TrimEnd('/')
        AccessKey = $v.accesskey
    }
}

function Invoke-ACSSignedGet {
    param([string]$Endpoint, [string]$AccessKey, [string]$PathAndQuery)
    $uri = $Endpoint + $PathAndQuery
    $hostName = ([Uri]$uri).Host
    $date = [DateTime]::UtcNow.ToString('r')
    $hash = '47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU='
    $toSign = "GET`n$PathAndQuery`n$date;$hostName;$hash"
    $h = [Security.Cryptography.HMACSHA256]::new([Convert]::FromBase64String($AccessKey))
    try {
        $sig = [Convert]::ToBase64String($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($toSign)))
    }
    finally {
        $h.Dispose()
    }
    $headers = @{
        'x-ms-date'           = $date
        'x-ms-content-sha256' = $hash
        Authorization         = "HMAC-SHA256 SignedHeaders=x-ms-date;host;x-ms-content-sha256&Signature=$sig"
        Accept                = 'application/json'
    }
    Invoke-RestMethod -Method Get -Uri $uri -Headers $headers
}

function Get-ACSInventory {
    param([hashtable]$ACS)
    $c = Parse-ACSConnectionString $ACS.ConnectionString
    $numbers = @()
    $path = "/phonenumbers?api-version=$($ACS.PhoneNumbersApiVersion)"
    do {
        $r = Invoke-ACSSignedGet $c.Endpoint $c.AccessKey $path
        $numbers += @($r.phoneNumbers)
        $next = Get-ObjValue $r 'nextLink'
        if ($next) { $path = ([Uri]$next).PathAndQuery }
    } while ($next)
    $sip = $null
    $sipError = $null
    try {
        $sip = Invoke-ACSSignedGet $c.Endpoint $c.AccessKey "/sip?api-version=$($ACS.SipRoutingApiVersion)"
    }
    catch {
        $sipError = $_.Exception.Message
    }
    [pscustomobject]@{
        Endpoint         = $c.Endpoint
        PurchasedNumbers = $numbers
        Sip              = $sip
        SipError         = $sipError
    }
}

function Connect-RequiredServices {
    param([hashtable]$Config)
    if (!(Get-Module -ListAvailable Microsoft.Graph.Authentication)) { throw 'Microsoft.Graph PowerShell SDK is required.' }
    if (!(Get-Module -ListAvailable MicrosoftTeams)) { throw 'MicrosoftTeams PowerShell module is required.' }
    Import-Module Microsoft.Graph.Authentication
    Import-Module Microsoft.Graph.Identity.DirectoryManagement
    Import-Module MicrosoftTeams
    Connect-MgGraph -TenantId $Config.TenantId -Scopes 'Domain.Read.All', 'Directory.Read.All' -NoWelcome
    Connect-MicrosoftTeams -TenantId $Config.TenantId | Out-Null
}

function Get-M365Readiness {
    param([object[]]$Trunks)
    $domains = @(Get-MgDomain -All)
    $gateways = @(Get-CsOnlinePSTNGateway)
    $rows = foreach ($t in $Trunks) {
        $fqdn = [string](Get-ObjValue $t 'fqdn')
        if (!$fqdn) { continue }
        $parts = $fqdn.Split('.')
        $required = if ($parts.Count -gt 2) { ($parts[1..($parts.Count - 1)] -join '.') } else { $fqdn }
        $d = $domains | Where-Object Id -ieq $required | Select-Object -First 1
        $g = $gateways | Where-Object Identity -ieq $fqdn | Select-Object -First 1
        [pscustomobject]@{
            SbcFqdn            = $fqdn
            RequiredDomain     = $required
            DomainRegistered   = [bool]$d
            DomainVerified     = if ($d) { [bool]$d.IsVerified } else { $false }
            TeamsGatewayExists = [bool]$g
            DomainStatus       = if (!$d) { 'Missing' } elseif (!$d.IsVerified) { 'RegisteredButUnverified' } else { 'VerifiedExactDomain' }
            FqdnStatus         = if ($g) { 'CollisionOrExisting' } else { 'Available' }
        }
    }
    $rows
}

function Get-D365Inventory {
    param([hashtable]$D365)
    if (!$D365.Enabled) { return @() }
    if (!(Get-Module -ListAvailable Az.Accounts)) { throw 'Az.Accounts is required for D365 discovery.' }
    Import-Module Az.Accounts
    $tok = Get-AzAccessToken -ResourceUrl $D365.EnvironmentUrl
    $token = if ($tok.Token -is [Security.SecureString]) { [Net.NetworkCredential]::new('', $tok.Token).Password } else { [string]$tok.Token }
    $h = @{
        Authorization = "Bearer $token"
        Accept        = 'application/json'
        Prefer        = 'odata.include-annotations="OData.Community.Display.V1.FormattedValue"'
    }
    $uri = $D365.EnvironmentUrl.TrimEnd('/') + '/api/data/v9.2/msdyn_ocphonenumbers?$filter=statecode eq 0'
    $all = @()
    do {
        $r = Invoke-RestMethod -Method Get -Uri $uri -Headers $h
        $all += @($r.value)
        $uri = Get-ObjValue $r '@odata.nextLink'
    } while ($uri)
    $all
}

function New-Reconciliation {
    param($ACSInventory, [object[]]$D365Records, [bool]$D365Enabled = $true)
    $purchased = @{}
    foreach ($n in $ACSInventory.PurchasedNumbers) {
        $purchased[(Normalize-PhoneNumber (Get-ObjValue $n 'phoneNumber'))] = $n
    }
    $routes = if ($ACSInventory.Sip) { @($ACSInventory.Sip.routes) } else { @() }
    $all = @{}
    foreach ($k in $purchased.Keys) { $all[$k] = $true }
    if ($D365Enabled) {
        foreach ($d in $D365Records) {
            $n = Normalize-PhoneNumber (Get-ObjValue $d 'msdyn_phonenumber')
            if ($n) { $all[$n] = $true }
        }
    }
    foreach ($n in $all.Keys) {
        $d = if ($D365Enabled) {
            $D365Records | Where-Object { (Normalize-PhoneNumber (Get-ObjValue $_ 'msdyn_phonenumber')) -eq $n } | Select-Object -First 1
        }
        else { $null }
        $routeMatches = @()
        foreach ($r in $routes) {
            $pat = Get-ObjValue $r 'numberPattern'
            if (!$pat) { $pat = Get-ObjValue $r 'pattern' }
            if ($pat) {
                try { if ($n -match $pat) { $routeMatches += $r } } catch { }
            }
        }
        $model = if ($purchased.ContainsKey($n)) { 'ACS Direct Offer' } elseif ($routeMatches.Count) { 'ACS Direct Routing' } else { 'Unknown' }
        $d365Status = if (!$D365Enabled) { 'NotApplicable' } elseif ($d) { 'Present' } else { 'Missing' }
        $blocker = if ($model -eq 'Unknown') { 'Unable to classify' } elseif ($D365Enabled -and !$d) { 'Missing from D365' } else { '' }
        [pscustomobject]@{
            PhoneNumber             = $n
            SourceModel             = $model
            InACSPurchasedInventory = $purchased.ContainsKey($n)
            ACSRouteMatches         = $routeMatches.Count
            D365Enabled             = $D365Enabled
            D365Status              = $d365Status
            InD365                  = if ($D365Enabled) { [bool]$d } else { $null }
            D365RecordId            = if ($d) { Get-ObjValue $d 'msdyn_ocphonenumberid' } else { $null }
            TargetModel             = if ($model -eq 'ACS Direct Offer') { 'Teams Calling Plan' } elseif ($model -eq 'ACS Direct Routing') { 'Teams Direct Routing' } else { 'Review' }
            BlockingIssue           = $blocker
        }
    }
}

function Export-CustomerDomainSteps {
    param([object[]]$DomainRows, [string]$Path)
    $missing = @($DomainRows | Where-Object { $_.DomainStatus -ne 'VerifiedExactDomain' })
    $text = @('# Customer actions: Microsoft 365 domain validation', '')
    foreach ($r in $missing) {
        $text += @(
            "## $($r.RequiredDomain)"
            "SBC FQDN: $($r.SbcFqdn)"
            "Current status: $($r.DomainStatus)"
            ''
            '1. Sign in to the Microsoft 365 admin center with a Domain Name Administrator or Global Administrator account.'
            '2. Go to Settings > Domains and select Add domain.'
            '3. Enter the exact required domain shown above.'
            '4. Add the TXT verification record supplied by Microsoft to the authoritative public DNS zone.'
            '5. Wait for DNS propagation, then return to Microsoft 365 and select Verify.'
            '6. Rerun this assessment. Do not create the Teams PSTN gateway until the domain is verified.'
            ''
        )
    }
    if (!$missing.Count) { $text += ('All required SBC domains are already registered and verified in Microsoft 365.') }
    Set-Content $Path $text -Encoding utf8
}

function Invoke-ACSContactCenterAssessment {
    [CmdletBinding()]
    param([hashtable]$Config, [string]$Mode, [string]$RootPath)
    Connect-RequiredServices $Config
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $out = Join-Path $RootPath "output/$stamp"
    New-Item -ItemType Directory -Force $out | Out-Null

    $acs = Get-ACSInventory $Config.ACS
    $d365 = @(Get-D365Inventory $Config.D365)
    $trunks = if ($acs.Sip) {
        if ($acs.Sip.trunks) { @($acs.Sip.trunks) } elseif ($acs.Sip.sipTrunks) { @($acs.Sip.sipTrunks) } else { @() }
    }
    else { @() }
    $domains = @(Get-M365Readiness $trunks)
    $d365Enabled = [bool]$Config.D365.Enabled
    $recon = @(New-Reconciliation $acs $d365 -D365Enabled $d365Enabled)

    $recon | Export-Csv (Join-Path $out 'Number-Reconciliation.csv') -NoTypeInformation -Encoding utf8BOM
    $domains | Export-Csv (Join-Path $out 'Domain-And-FQDN-Readiness.csv') -NoTypeInformation -Encoding utf8BOM
    Export-CustomerDomainSteps $domains (Join-Path $out 'Customer-Domain-Steps.md')

    $port = @($recon | Where-Object SourceModel -EQ 'ACS Direct Offer' | ForEach-Object {
            [pscustomobject]@{
                PhoneNumber              = $_.PhoneNumber
                DestinationTeamsTenantId = $Config.TenantId
                ACSImmutableResourceId   = $Config.ACS.ImmutableResourceId
                ACSAzureResourceId       = $Config.ACS.AzureResourceId
                AzureSubscriptionId      = $Config.ACS.SubscriptionId
                TargetTeamsPSTNModel     = 'Calling Plan'
                RequestedCutoverUtc      = ''
                ReleaseFromACSBeforeMove = 'NO'
            }
        })
    $port | Export-Csv (Join-Path $out 'DirectOffer-Porting-Package.csv') -NoTypeInformation -Encoding utf8BOM

    $blockers = @($recon | Where-Object BlockingIssue) + @($domains | Where-Object { $_.DomainStatus -ne 'VerifiedExactDomain' -or $_.FqdnStatus -eq 'CollisionOrExisting' })
    $summary = [ordered]@{
        AssessmentScenario = $(if ($d365Enabled) { 'ACS-D365-Teams' } else { 'ACS-Teams-Only' })
        D365Enabled        = $d365Enabled
        GeneratedAtUtc     = (Get-Date).ToUniversalTime().ToString('o')
        Mode               = $Mode
        ReadOnly           = $true
        PurchasedNumbers   = $acs.PurchasedNumbers.Count
        D365Numbers        = $d365.Count
        DirectOffer        = @($recon | Where-Object SourceModel -EQ 'ACS Direct Offer').Count
        DirectRouting      = @($recon | Where-Object SourceModel -EQ 'ACS Direct Routing').Count
        Unknown            = @($recon | Where-Object SourceModel -EQ 'Unknown').Count
        Trunks             = $trunks.Count
        DomainChecks       = $domains.Count
        Blockers           = $blockers.Count
        ExecutionSupported = $false
        OutputPath         = $out
    }
    $summary | ConvertTo-Json | Set-Content (Join-Path $out 'Assessment-Summary.json') -Encoding utf8
    [ordered]@{ ACS = $acs; D365 = $d365; DomainReadiness = $domains; Reconciliation = $recon; Summary = $summary } |
        ConvertTo-Json -Depth 30 | Set-Content (Join-Path $out 'Assessment-Raw.json') -Encoding utf8

    Write-Host "Assessment complete: $out"
    Write-Host "Blockers: $($blockers.Count)"
    Write-Warning 'This release is assessment and plan generation only. It does not modify ACS, Teams, M365 domains, or D365.'
}

Export-ModuleMember -Function Invoke-ACSContactCenterAssessment
