#requires -Version 7.2
<#
.SYNOPSIS
  Validates or provisions Teams Phone Extensibility from one authoritative JSON input.
.DESCRIPTION
  The JSON file supplied through -InputPath is the only persisted source for tenant,
  approval, application, ACS, Resource Account, number, Event Grid, and D365-binding
  values. No general config or migration-plan file is read during provisioning.
#>
[CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='High')]
param(
    [Parameter(Mandatory)][string]$InputPath,
    [string]$SchemaPath = (Join-Path $PSScriptRoot 'schema/tpe-provisioning-input.schema.json'),
    [switch]$Execute
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-Value($Value, [string]$Name) {
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) { throw "Missing required value: $Name" }
}
function Test-GuidEqual([string]$Left,[string]$Right) { return ([guid]$Left -eq [guid]$Right) }
function Wait-ApplicationInstance([string]$Identity,[int]$Seconds=180) {
    $end=(Get-Date).AddSeconds($Seconds)
    do {
        $ra=Get-CsOnlineApplicationInstance -Identity $Identity -ErrorAction SilentlyContinue
        if($ra -and $ra.ObjectId){return $ra}
        Start-Sleep -Seconds 5
    } while((Get-Date)-lt$end)
    throw "Resource Account did not become available within $Seconds seconds: $Identity"
}
function Assert-InputConsistency($Input) {
    if($Input.workloadMode -eq 'ACS-Teams-Only'){
        foreach($ra in $Input.resourceAccounts){if($null -ne $ra.d365Binding){throw "d365Binding must be null or omitted in ACS-Teams-Only mode for $($ra.userPrincipalName)."}}
    }
    if($Input.changeApproval.status -ne 'Approved'){throw 'changeApproval.status must be Approved.'}
    if($Input.changeApproval.expiresAtUtc -and ([datetime]$Input.changeApproval.expiresAtUtc).ToUniversalTime() -le [datetime]::UtcNow){throw 'The approved change window has expired.'}
    foreach($ra in $Input.resourceAccounts){
        if(-not(Test-GuidEqual $ra.applicationId $Input.application.applicationId)){throw "ApplicationId mismatch for $($ra.userPrincipalName)."}
        if([string]$ra.acsImmutableResourceId -ne [string]$Input.acs.immutableResourceId){throw "ACS immutable Resource ID mismatch for $($ra.userPrincipalName)."}
        if($ra.operation -eq 'Reuse' -and -not $ra.objectId){throw "objectId is required when operation=Reuse for $($ra.userPrincipalName)."}
        if($ra.phoneAssignment.phoneNumberType -eq 'DirectRouting' -and -not $ra.phoneAssignment.voiceRoutingPolicy){Write-Warning "No voiceRoutingPolicy is specified for Direct Routing Resource Account $($ra.userPrincipalName)."}
    }
}
function Get-EventGridSubscriptionState($Input) {
    if($Input.eventGrid.deliveryMode -ne 'EventGrid'){return [pscustomobject]@{Status='NotApplicable';Subscription=$null}}
    if(!(Get-Module -ListAvailable Az.EventGrid)){return [pscustomobject]@{Status='Az.EventGridModuleMissing';Subscription=$null}}
    Import-Module Az.EventGrid -ErrorAction Stop
    $resourceId=[string]$Input.acs.azureResourceId
    Assert-Value $resourceId 'acs.azureResourceId for Event Grid'
    $s=Get-AzEventGridSubscription -SourceResourceId $resourceId -EventSubscriptionName $Input.eventGrid.subscriptionName -ErrorAction SilentlyContinue
    if(!$s){return [pscustomobject]@{Status='Missing';Subscription=$null}}
    $types=@($s.Filter.IncludedEventType)
    $hasIncoming=$types -contains 'Microsoft.Communication.IncomingCall'
    $endpoint=[string]$s.Destination.EndpointBaseUrl
    $endpointMatch=(!$endpoint -or $endpoint.TrimEnd('/') -eq ([string]$Input.eventGrid.endpoint.url).TrimEnd('/'))
    [pscustomobject]@{Status=$(if($hasIncoming -and $endpointMatch){'Valid'}elseif(!$hasIncoming){'MissingIncomingCallEvent'}else{'EndpointMismatch'});Subscription=$s}
}
function New-RequestedEventGridSubscription($Input) {
    if($Input.eventGrid.endpoint.endpointType -notin @('WebHook','AzureFunction')){throw 'Automated creation currently supports WebHook and AzureFunction endpoints only. Other endpoint types must be provisioned separately.'}
    $params=@{
        SourceResourceId=[string]$Input.acs.azureResourceId
        EventSubscriptionName=[string]$Input.eventGrid.subscriptionName
        IncludedEventType=@($Input.eventGrid.eventTypes)
        MaxDeliveryAttempt=[int]$Input.eventGrid.retryPolicy.maxDeliveryAttempts
        EventTimeToLiveInMinute=[int]$Input.eventGrid.retryPolicy.eventTimeToLiveMinutes
    }
    if($Input.eventGrid.endpoint.endpointType -eq 'WebHook'){$params.Endpoint=[string]$Input.eventGrid.endpoint.url}
    else{$params.Endpoint=[string]$Input.eventGrid.endpoint.url}
    New-AzEventGridSubscription @params
}

if(!(Test-Path $InputPath)){throw "Input file not found: $InputPath"}
if(!(Test-Path $SchemaPath)){throw "Schema file not found: $SchemaPath"}
$json=Get-Content $InputPath -Raw
if(Get-Command Test-Json -ErrorAction SilentlyContinue){if(-not(Test-Json -Json $json -SchemaFile $SchemaPath)){throw 'Provisioning input failed JSON Schema validation.'}}
$inputData=$json|ConvertFrom-Json
Assert-InputConsistency $inputData

Write-Host "Authoritative input: $((Resolve-Path $InputPath).Path)"
Write-Host "Plan approval: $($inputData.changeApproval.planId) / $($inputData.changeApproval.changeReference)"
if(-not $Execute){Write-Host 'PREVIEW ONLY. No tenant changes will be made.' -ForegroundColor Yellow}

Import-Module MicrosoftTeams -ErrorAction Stop
Connect-MicrosoftTeams -TenantId $inputData.tenantId|Out-Null

$result=[Collections.Generic.List[object]]::new()
foreach($raInput in $inputData.resourceAccounts){
    $upn=[string]$raInput.userPrincipalName;$phone=[string]$raInput.phoneAssignment.phoneNumber
    Write-Host "$phone -> $upn ($($raInput.phoneAssignment.phoneNumberType))"
    $existing=Get-CsOnlineApplicationInstance -Identity $upn -ErrorAction SilentlyContinue
    if($raInput.operation -eq 'Create' -and $existing){throw "Resource Account already exists but operation=Create: $upn"}
    if($raInput.operation -in @('Reuse','Update') -and -not $existing){throw "Resource Account does not exist but operation=$($raInput.operation): $upn"}
    if($existing -and $raInput.objectId -and ([guid]$existing.ObjectId -ne [guid]$raInput.objectId)){throw "Resource Account objectId mismatch: $upn"}

    if(!$existing){
        if($Execute -and $PSCmdlet.ShouldProcess($upn,'Create TPE Resource Account')){
            New-CsOnlineApplicationInstance -UserPrincipalName $upn -DisplayName $raInput.displayName -ApplicationId $raInput.applicationId|Out-Null
            $existing=Wait-ApplicationInstance $upn
        } else {Write-Host "  PREVIEW: create Resource Account $upn"}
    }
    if($Execute -and $existing){
        if($PSCmdlet.ShouldProcess($upn,'Associate application and ACS resource')){
            Set-CsOnlineApplicationInstance -Identity $upn -ApplicationId $raInput.applicationId -AcsResourceId $raInput.acsImmutableResourceId|Out-Null
            Sync-CsOnlineApplicationInstance -ObjectId $existing.ObjectId -ApplicationId $raInput.applicationId|Out-Null
        }
        if($raInput.phoneAssignment.assignmentMode -eq 'Assign' -and $PSCmdlet.ShouldProcess($upn,"Assign $phone")){
            $assign=@{Identity=$upn;PhoneNumber=$phone;PhoneNumberType=[string]$raInput.phoneAssignment.phoneNumberType}
            if($raInput.phoneAssignment.emergencyLocationId){$assign.LocationId=[string]$raInput.phoneAssignment.emergencyLocationId}
            Set-CsPhoneNumberAssignment @assign|Out-Null
        }
        if($raInput.phoneAssignment.voiceRoutingPolicy -and $PSCmdlet.ShouldProcess($upn,"Grant voice routing policy $($raInput.phoneAssignment.voiceRoutingPolicy)")){
            Grant-CsOnlineVoiceRoutingPolicy -Identity $upn -PolicyName $raInput.phoneAssignment.voiceRoutingPolicy
        }
    } else {Write-Host "  PREVIEW: associate AppId, ACS resource, and $phone"}
    $result.Add([pscustomobject]@{UserPrincipalName=$upn;ObjectId=if($existing){$existing.ObjectId}else{$raInput.objectId};ApplicationId=$raInput.applicationId;AcsResourceId=$raInput.acsImmutableResourceId;PhoneNumber=$phone;PhoneNumberType=$raInput.phoneAssignment.phoneNumberType;Operation=$raInput.operation;Executed=[bool]$Execute})
}

$eg=Get-EventGridSubscriptionState $inputData
Write-Host "Event Grid status: $($eg.Status)"
if($inputData.eventGrid.deliveryMode -eq 'EventGrid' -and $inputData.eventGrid.subscriptionMode -eq 'CreateIfMissing' -and $eg.Status -eq 'Missing'){
    if($Execute -and $PSCmdlet.ShouldProcess($inputData.eventGrid.subscriptionName,'Create Event Grid IncomingCall subscription')){New-RequestedEventGridSubscription $inputData|Out-Null}
    else{Write-Host "PREVIEW: create Event Grid subscription $($inputData.eventGrid.subscriptionName)"}
}
if($inputData.eventGrid.subscriptionMode -eq 'UpdateExisting' -and $eg.Status -ne 'Valid'){throw 'UpdateExisting is intentionally blocked in this release. Review ownership and use an approved dedicated update workflow.'}

$outDir=Split-Path (Resolve-Path $InputPath).Path -Parent
$result|Export-Csv (Join-Path $outDir 'Teams-TPE-Provisioning-Result.csv') -NoTypeInformation
[ordered]@{InputPath=(Resolve-Path $InputPath).Path;InputSha256=(Get-FileHash $InputPath -Algorithm SHA256).Hash;WorkloadMode=$inputData.workloadMode;PlanId=$inputData.changeApproval.planId;ChangeReference=$inputData.changeApproval.changeReference;Executed=[bool]$Execute;EventGridStatus=$eg.Status;CompletedAtUtc=(Get-Date).ToUniversalTime().ToString('o')}|ConvertTo-Json|Set-Content (Join-Path $outDir 'Teams-TPE-Provisioning-Audit.json') -Encoding utf8
Write-Host 'Provisioning workflow completed. The input SHA-256 was recorded in the audit file.' -ForegroundColor Green
Write-Warning 'License assignment, Teams Extension access assignment, endpoint handshake, IncomingCall test, and D365 binding remain separately validated gates unless implemented by an approved downstream workflow.'
