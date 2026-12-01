Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-DvToken([string]$Url) {
    Import-Module Az.Accounts
    $t = Get-AzAccessToken -ResourceUrl $Url
    if ($t.Token -is [Security.SecureString]) { [Net.NetworkCredential]::new('', $t.Token).Password } else { [string]$t.Token }
}

function Invoke-DvAll([string]$Uri, [hashtable]$Headers) {
    $a = @()
    do {
        $r = Invoke-RestMethod -Method Get -Uri $Uri -Headers $Headers
        $a += @($r.value)
        $Uri = $r.'@odata.nextLink'
    } while ($Uri)
    $a
}

function Invoke-DvSafe([string]$Base, [string]$Relative, [hashtable]$Headers, [string]$Name) {
    try {
        [pscustomobject]@{ Name = $Name; Succeeded = $true; Records = @(Invoke-DvAll "$Base/$Relative" $Headers); Error = $null }
    }
    catch {
        [pscustomobject]@{ Name = $Name; Succeeded = $false; Records = @(); Error = $_.Exception.Message }
    }
}

function Get-D365Topology {
    [CmdletBinding()]
    param([hashtable]$Config, [string]$OutputPath)
    # OutputPath is optional: when omitted nothing is written and the result object is returned only.
    if (!$Config.D365.Enabled) {
        $status = @([pscustomobject]@{ Dataset = 'D365Topology'; Status = 'NotApplicable'; Succeeded = $null; RecordCount = 0; Error = $null })
        if ($OutputPath) { $status | Export-Csv (Join-Path $OutputPath 'D365-Topology-Status.csv') -NoTypeInformation -Encoding utf8BOM }
        return [pscustomobject]@{ Enabled = $false; Status = $status; Datasets = @{}; Reason = 'D365 disabled by configuration' }
    }
    $url = $Config.D365.EnvironmentUrl.TrimEnd('/')
    $h = @{
        Authorization = "Bearer $(Get-DvToken $url)"
        Accept        = 'application/json'
        Prefer        = 'odata.include-annotations="OData.Community.Display.V1.FormattedValue"'
    }
    $b = "$url/api/data/v9.2"
    $sets = @(
        @{ N = 'PhoneNumbers'; Q = 'msdyn_ocphonenumbers?$filter=statecode eq 0&$expand=msdyn_msdyn_liveworkstream_msdyn_ocphonenumber($select=msdyn_liveworkstreamid,msdyn_name),msdyn_msdyn_queue_msdyn_ocphonenumber($select=queueid,name)' }
        @{ N = 'PhoneNumberRoutes'; Q = 'msdyn_ocphonenumberroutes?$select=msdyn_ocphonenumberrouteid,msdyn_name,msdyn_pattern' }
        @{ N = 'Workstreams'; Q = 'msdyn_liveworkstreams?$select=msdyn_liveworkstreamid,msdyn_name,msdyn_channel,statecode,statuscode' }
        @{ N = 'Queues'; Q = 'queues?$select=queueid,name,emailaddress,statecode' }
        @{ N = 'ProviderSettings'; Q = 'msdyn_occommunicationprovidersettings?$select=msdyn_occommunicationprovidersettingid,msdyn_name,statecode,statuscode' }
        @{ N = 'ProviderSettingEntries'; Q = 'msdyn_occommunicationprovidersettingentries?$select=msdyn_occommunicationprovidersettingentryid,msdyn_name,msdyn_key,msdyn_value' }
        @{ N = 'ResourceAccountUsers'; Q = 'systemusers?$select=systemuserid,fullname,domainname,azureactivedirectoryobjectid&$filter=azureactivedirectoryobjectid ne null' }
    )
    $results = @{}
    foreach ($s in $sets) { $results[$s.N] = Invoke-DvSafe $b $s.Q $h $s.N }
    $status = foreach ($k in $results.Keys) {
        [pscustomobject]@{ Dataset = $k; Status = $(if ($results[$k].Succeeded) { 'Succeeded' } else { 'Failed' }); Succeeded = $results[$k].Succeeded; RecordCount = $results[$k].Records.Count; Error = $results[$k].Error }
    }
    if ($OutputPath) {
        foreach ($k in $results.Keys) {
            ConvertTo-Json -InputObject @($results[$k].Records) -Depth 20 | Set-Content (Join-Path $OutputPath "D365-$k.json") -Encoding utf8
        }
        $status | Export-Csv (Join-Path $OutputPath 'D365-Topology-Status.csv') -NoTypeInformation -Encoding utf8BOM
    }
    [pscustomobject]@{ Enabled = $true; Datasets = $results; Status = $status }
}

Export-ModuleMember -Function Get-D365Topology
