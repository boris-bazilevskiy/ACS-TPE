Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-TpeProvisioningInput {
    param([string]$Json, [string]$SchemaPath)
    if (!(Test-Path $SchemaPath -PathType Leaf)) { throw "Schema file not found: $SchemaPath" }
    try {
        if (!(Test-Json -Json $Json -SchemaFile $SchemaPath -ErrorAction Stop)) {
            throw 'Provisioning input failed JSON Schema validation.'
        }
        $spec = $Json | ConvertFrom-Json -AsHashtable
    }
    catch { throw [ArgumentException]::new("Invalid provisioning input: $($_.Exception.Message)") }
    if ($spec.workloadMode -eq 'ACS-Teams-Only') {
        foreach ($ra in $spec.resourceAccounts) {
            if ($null -ne $ra.d365Binding) { throw [ArgumentException]::new("d365Binding must be null or omitted in ACS-Teams-Only mode for $($ra.userPrincipalName).") }
        }
    }
    if ($spec.changeApproval.status -ne 'Approved') { throw [ArgumentException]::new('changeApproval.status must be Approved.') }
    foreach ($ra in $spec.resourceAccounts) {
        if ([guid]$ra.applicationId -ne [guid]$spec.application.applicationId) { throw [ArgumentException]::new("ApplicationId mismatch for $($ra.userPrincipalName).") }
        if ([string]$ra.acsImmutableResourceId -ne [string]$spec.acs.immutableResourceId) { throw [ArgumentException]::new("ACS immutable Resource ID mismatch for $($ra.userPrincipalName).") }
        if ($ra.operation -eq 'Reuse' -and !$ra.objectId) { throw [ArgumentException]::new("objectId is required when operation=Reuse for $($ra.userPrincipalName).") }
        if ($ra.phoneAssignment.phoneNumberType -eq 'DirectRouting' -and !$ra.phoneAssignment.voiceRoutingPolicy) {
            Write-Warning "No voiceRoutingPolicy is specified for Direct Routing Resource Account $($ra.userPrincipalName)."
        }
    }
}

Export-ModuleMember -Function Assert-TpeProvisioningInput
