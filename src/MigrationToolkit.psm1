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

function Get-AuthSettings {
    param([hashtable]$Config)
    $a = if ($Config.ContainsKey('Auth') -and $Config.Auth) { $Config.Auth } else { @{} }
    $method = if ($a.ContainsKey('Method') -and $a.Method) { [string]$a.Method } else { 'Interactive' }
    if ($method -notin @('Interactive', 'DeviceCode', 'Certificate')) { throw "Unsupported Auth.Method '$method'. Use Interactive, DeviceCode or Certificate." }
    if ($method -eq 'Certificate' -and (!$a.ClientId -or !$a.CertificateThumbprint)) { throw 'Auth.Method Certificate requires Auth.ClientId and Auth.CertificateThumbprint.' }
    [pscustomobject]@{
        Method                = $method
        ClientId              = if ($a.ContainsKey('ClientId')) { [string]$a.ClientId } else { $null }
        CertificateThumbprint = if ($a.ContainsKey('CertificateThumbprint')) { [string]$a.CertificateThumbprint } else { $null }
    }
}

function Connect-RequiredServices {
    # Read-only sign-in for assessment. Supports interactive (browser), device code (headless/web runner)
    # and app-only certificate auth. Requested Graph scopes stay read-only; Directory.Read.All also covers
    # the license checks (subscribed SKUs and user license assignments).
    # -SkipTeams / -SkipAzure are used by licensing-only runs that do not need those services.
    param([hashtable]$Config, [switch]$SkipTeams, [switch]$SkipAzure)
    if (!(Get-Module -ListAvailable Microsoft.Graph.Authentication)) { throw 'Microsoft.Graph PowerShell SDK is required.' }
    if (!$SkipTeams -and !(Get-Module -ListAvailable MicrosoftTeams)) { throw 'MicrosoftTeams PowerShell module is required.' }
    $auth = Get-AuthSettings $Config
    Import-Module Microsoft.Graph.Authentication
    Import-Module Microsoft.Graph.Identity.DirectoryManagement
    if (!$SkipTeams) { Import-Module MicrosoftTeams }
    Write-Host "Signing in to tenant $($Config.TenantId) using $($auth.Method) authentication (read-only)."
    switch ($auth.Method) {
        'Certificate' {
            Connect-MgGraph -TenantId $Config.TenantId -ClientId $auth.ClientId -CertificateThumbprint $auth.CertificateThumbprint -NoWelcome
            if (!$SkipTeams) { Connect-MicrosoftTeams -TenantId $Config.TenantId -ApplicationId $auth.ClientId -CertificateThumbprint $auth.CertificateThumbprint | Out-Null }
        }
        'DeviceCode' {
            Connect-MgGraph -TenantId $Config.TenantId -Scopes 'Domain.Read.All', 'Directory.Read.All' -UseDeviceCode -NoWelcome
            if (!$SkipTeams) { Connect-MicrosoftTeams -TenantId $Config.TenantId -UseDeviceAuthentication | Out-Null }
        }
        default {
            Connect-MgGraph -TenantId $Config.TenantId -Scopes 'Domain.Read.All', 'Directory.Read.All' -NoWelcome
            if (!$SkipTeams) { Connect-MicrosoftTeams -TenantId $Config.TenantId | Out-Null }
        }
    }
    if (!$SkipAzure -and $Config.ContainsKey('D365') -and $Config.D365 -and $Config.D365.Enabled) {
        if (!(Get-Module -ListAvailable Az.Accounts)) { throw 'Az.Accounts is required for D365 discovery.' }
        Import-Module Az.Accounts
        $ctx = Get-AzContext -ErrorAction SilentlyContinue
        if (!$ctx -or [string]$ctx.Tenant.Id -ne [string]$Config.TenantId) {
            switch ($auth.Method) {
                'Certificate' { Connect-AzAccount -ServicePrincipal -Tenant $Config.TenantId -ApplicationId $auth.ClientId -CertificateThumbprint $auth.CertificateThumbprint | Out-Null }
                'DeviceCode' { Connect-AzAccount -Tenant $Config.TenantId -UseDeviceAuthentication | Out-Null }
                default { Connect-AzAccount -Tenant $Config.TenantId | Out-Null }
            }
        }
    }
}

function Get-M365Readiness {
    # Domains and Gateways can be supplied (tests, demo data); otherwise they are read from Graph and Teams.
    param([object[]]$Trunks, [object[]]$Domains, [object[]]$Gateways)
    $domains = if ($PSBoundParameters.ContainsKey('Domains')) { @($Domains) } else { @(Get-MgDomain -All) }
    $gateways = if ($PSBoundParameters.ContainsKey('Gateways')) { @($Gateways) } else { @(Get-CsOnlinePSTNGateway) }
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

function ConvertTo-CustomerDomainSteps {
    param([object[]]$DomainRows)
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
    ($text -join "`n")
}

function New-DirectOfferPortingPackage {
    param([object[]]$Reconciliation, [hashtable]$Config)
    @($Reconciliation | Where-Object SourceModel -EQ 'ACS Direct Offer' | ForEach-Object {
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
}

function New-AssessmentResult {
    # Pure: turns collected inventories into the assessment result object. No I/O, no sign-in.
    param([hashtable]$Config, [string]$Mode, $ACSInventory, [object[]]$D365Records, [object[]]$Trunks, [object[]]$DomainReadiness)
    $d365Enabled = [bool]($Config.ContainsKey('D365') -and $Config.D365 -and $Config.D365.Enabled)
    $recon = @(New-Reconciliation $ACSInventory @($D365Records) -D365Enabled $d365Enabled | Sort-Object PhoneNumber)
    $domains = @($DomainReadiness)
    $port = New-DirectOfferPortingPackage $recon $Config
    $blockers = @($recon | Where-Object BlockingIssue) + @($domains | Where-Object { $_.DomainStatus -ne 'VerifiedExactDomain' -or $_.FqdnStatus -eq 'CollisionOrExisting' })
    $summary = [ordered]@{
        AssessmentScenario = $(if ($d365Enabled) { 'ACS-D365-Teams' } else { 'ACS-Teams-Only' })
        D365Enabled        = $d365Enabled
        GeneratedAtUtc     = (Get-Date).ToUniversalTime().ToString('o')
        Mode               = $Mode
        ReadOnly           = $true
        PurchasedNumbers   = @($ACSInventory.PurchasedNumbers).Count
        D365Numbers        = @($D365Records).Count
        DirectOffer        = @($recon | Where-Object SourceModel -EQ 'ACS Direct Offer').Count
        DirectRouting      = @($recon | Where-Object SourceModel -EQ 'ACS Direct Routing').Count
        Unknown            = @($recon | Where-Object SourceModel -EQ 'Unknown').Count
        Trunks             = @($Trunks).Count
        DomainChecks       = $domains.Count
        Blockers           = $blockers.Count
        ExecutionSupported = $false
        OutputPath         = $null
    }
    [pscustomobject]@{
        ACS             = $ACSInventory
        D365            = @($D365Records)
        DomainReadiness = $domains
        Reconciliation  = $recon
        PortingPackage  = $port
        DomainSteps     = ConvertTo-CustomerDomainSteps $domains
        Summary         = $summary
    }
}

function Export-ACSAssessment {
    param($Assessment, [string]$OutputPath)
    New-Item -ItemType Directory -Force $OutputPath | Out-Null
    $Assessment.Summary.OutputPath = $OutputPath
    $Assessment.Reconciliation | Export-Csv (Join-Path $OutputPath 'Number-Reconciliation.csv') -NoTypeInformation -Encoding utf8BOM
    $Assessment.DomainReadiness | Export-Csv (Join-Path $OutputPath 'Domain-And-FQDN-Readiness.csv') -NoTypeInformation -Encoding utf8BOM
    Set-Content (Join-Path $OutputPath 'Customer-Domain-Steps.md') $Assessment.DomainSteps -Encoding utf8
    $Assessment.PortingPackage | Export-Csv (Join-Path $OutputPath 'DirectOffer-Porting-Package.csv') -NoTypeInformation -Encoding utf8BOM
    $Assessment.Summary | ConvertTo-Json | Set-Content (Join-Path $OutputPath 'Assessment-Summary.json') -Encoding utf8
    # ACS inventory is returned by the service without secrets; the connection string is never written.
    [ordered]@{ ACS = $Assessment.ACS; D365 = $Assessment.D365; DomainReadiness = $Assessment.DomainReadiness; Reconciliation = $Assessment.Reconciliation; Summary = $Assessment.Summary } |
        ConvertTo-Json -Depth 30 | Set-Content (Join-Path $OutputPath 'Assessment-Raw.json') -Encoding utf8
}

function Get-SipTrunks {
    param($ACSInventory)
    if (!$ACSInventory.Sip) { return @() }
    $t = Get-ObjValue $ACSInventory.Sip 'trunks'
    if (!$t) { $t = Get-ObjValue $ACSInventory.Sip 'sipTrunks' }
    if (!$t) { return @() }
    # ACS SIP API returns trunks as a dictionary keyed by FQDN; normalise to objects with an fqdn property.
    if ($t -is [System.Collections.IEnumerable] -and $t -isnot [string] -and $t -isnot [System.Collections.IDictionary] -and $t -isnot [pscustomobject]) { return @($t) }
    @($t.PSObject.Properties | ForEach-Object {
            $o = [ordered]@{ fqdn = $_.Name }
            if ($_.Value) { foreach ($p in $_.Value.PSObject.Properties) { $o[$p.Name] = $p.Value } }
            [pscustomobject]$o
        })
}

function Invoke-ACSContactCenterAssessment {
    [CmdletBinding()]
    param([hashtable]$Config, [string]$Mode, [string]$RootPath, [string]$OutputPath, [switch]$SkipConnect)
    if (!$SkipConnect) { Connect-RequiredServices $Config }
    if (!$OutputPath) { $OutputPath = Join-Path $RootPath "output/$(Get-Date -Format 'yyyyMMdd-HHmmss')" }

    Write-Host 'Collecting ACS number inventory and SIP configuration...'
    $acs = Get-ACSInventory $Config.ACS
    Write-Host 'Collecting D365 phone numbers...'
    $d365 = @(Get-D365Inventory $Config.D365)
    $trunks = @(Get-SipTrunks $acs)
    Write-Host 'Checking Microsoft 365 domains and Teams PSTN gateways...'
    $domains = @(Get-M365Readiness $trunks)
    $result = New-AssessmentResult -Config $Config -Mode $Mode -ACSInventory $acs -D365Records $d365 -Trunks $trunks -DomainReadiness $domains
    Export-ACSAssessment $result $OutputPath

    Write-Host "Assessment complete: $OutputPath"
    Write-Host "Blockers: $($result.Summary.Blockers)"
    Write-Warning 'This release is assessment and plan generation only. It does not modify ACS, Teams, M365 domains, or D365.'
    $result
}

Export-ModuleMember -Function Invoke-ACSContactCenterAssessment, New-AssessmentResult, Export-ACSAssessment, New-Reconciliation, Normalize-PhoneNumber, ConvertTo-CustomerDomainSteps, New-DirectOfferPortingPackage, Get-AuthSettings, Get-SipTrunks, Get-M365Readiness, Connect-RequiredServices
