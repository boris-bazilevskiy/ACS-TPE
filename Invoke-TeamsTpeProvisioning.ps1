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
function Wait-ApplicationInstance([string]$Identity,[int]$Seconds=180) {
    $end=(Get-Date).AddSeconds($Seconds)
    do {
        $ra=Get-CsOnlineApplicationInstance -Identity $Identity -ErrorAction SilentlyContinue
        if($ra -and $ra.ObjectId){return $ra}
        Start-Sleep -Seconds 5
    } while((Get-Date)-lt$end)
    throw "Resource Account did not become available within $Seconds seconds: $Identity"
}
# Runs one tenant-changing action and records what really happened, so -WhatIf, preview and declined
# confirmations are never reported as executed. Returns $true only when the action ran.
function Invoke-TpeAction([string]$Target,[string]$Action,[scriptblock]$Do,[string]$SkipReason,[string]$Type,[System.Collections.IDictionary]$Context) {
    $state=if($SkipReason){'Skipped'}
        elseif(-not $Execute){'Preview'}
        elseif($PSCmdlet.ShouldProcess($Target,$Action)){
            Invoke-TpeRecordedChange -Journal $journal -Path $journalPath -Type $Type -Context $Context -Do $Do
            'Done'
        }
        elseif($WhatIfPreference){'WhatIf'}
        else{'Declined'}
    $msg=if($SkipReason){"$Action - skipped: $SkipReason"}else{$Action}
    if($state -ne 'Done'){Write-Host "  $($state.ToUpperInvariant()): $msg ($Target)"}else{Write-Host "  DONE: $Action ($Target)"}
    $script:actions.Add([pscustomobject]@{Target=$Target;Action=$Action;State=$state;Detail=$SkipReason;AtUtc=(Get-Date).ToUniversalTime().ToString('o')})
    return ($state -eq 'Done')
}
function Get-EventGridSubscriptionState($Spec) {
    if($Spec.eventGrid.deliveryMode -ne 'EventGrid'){return [pscustomobject]@{Status='NotApplicable';Subscription=$null}}
    if(!(Get-Module -ListAvailable Az.EventGrid)){return [pscustomobject]@{Status='Az.EventGridModuleMissing';Subscription=$null}}
    Import-Module Az.EventGrid -ErrorAction Stop
    $resourceId=[string]$Spec.acs.azureResourceId
    Assert-Value $resourceId 'acs.azureResourceId for Event Grid'
    $s=Get-AzEventGridSubscription -SourceResourceId $resourceId -EventSubscriptionName $Spec.eventGrid.subscriptionName -ErrorAction SilentlyContinue
    if(!$s){return [pscustomobject]@{Status='Missing';Subscription=$null}}
    $types=@($s.Filter.IncludedEventType)
    $hasIncoming=$types -contains 'Microsoft.Communication.IncomingCall'
    $endpoint=[string]$s.Destination.EndpointBaseUrl
    $endpointMatch=(!$endpoint -or $endpoint.TrimEnd('/') -eq ([string]$Spec.eventGrid.endpoint.url).TrimEnd('/'))
    [pscustomobject]@{Status=$(if($hasIncoming -and $endpointMatch){'Valid'}elseif(!$hasIncoming){'MissingIncomingCallEvent'}else{'EndpointMismatch'});Subscription=$s}
}
function New-RequestedEventGridSubscription($Spec) {
    if($Spec.eventGrid.endpoint.endpointType -notin @('WebHook','AzureFunction')){throw 'Automated creation currently supports WebHook and AzureFunction endpoints only. Other endpoint types must be provisioned separately.'}
    $params=@{
        SourceResourceId=[string]$Spec.acs.azureResourceId
        EventSubscriptionName=[string]$Spec.eventGrid.subscriptionName
        IncludedEventType=@($Spec.eventGrid.eventTypes)
        MaxDeliveryAttempt=[int]$Spec.eventGrid.retryPolicy.maxDeliveryAttempts
        EventTimeToLiveInMinute=[int]$Spec.eventGrid.retryPolicy.eventTimeToLiveMinutes
    }
    if($Spec.eventGrid.endpoint.endpointType -eq 'WebHook'){$params.Endpoint=[string]$Spec.eventGrid.endpoint.url}
    else{$params.Endpoint=[string]$Spec.eventGrid.endpoint.url}
    New-AzEventGridSubscription @params
}

if(!(Test-Path $InputPath)){throw "Input file not found: $InputPath"}
if(!(Test-Path $SchemaPath)){throw "Schema file not found: $SchemaPath"}
$json=Get-Content $InputPath -Raw
Import-Module (Join-Path $PSScriptRoot 'src/TpeProvisioning.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'src\TpeRollback.psm1') -Force
Assert-TpeProvisioningInput -Json $json -SchemaPath $SchemaPath
$inputData=$json|ConvertFrom-Json

Write-Host "Authoritative input: $((Resolve-Path $InputPath).Path)"
Write-Host "Plan approval: $($inputData.changeApproval.planId) / $($inputData.changeApproval.changeReference)"
if(-not $Execute){Write-Host 'PREVIEW ONLY. No tenant changes will be made.' -ForegroundColor Yellow}

Import-Module MicrosoftTeams -ErrorAction Stop
Connect-MicrosoftTeams -TenantId $inputData.tenantId|Out-Null

$result=[Collections.Generic.List[object]]::new()
$script:actions=[Collections.Generic.List[object]]::new()
$runMode=if(-not $Execute){'Preview'}elseif($WhatIfPreference){'WhatIf'}else{'Execute'}
$outDir=Split-Path (Resolve-Path $InputPath).Path -Parent
$journalPath=Join-Path $outDir 'Teams-TPE-Change-Journal.json'
$journal=New-TpeJournal -TenantId $inputData.tenantId -InputSha256 (Get-FileHash $InputPath -Algorithm SHA256).Hash
$journalLock=$null
try {
if($runMode -eq 'Execute'){
    $journalLock=[IO.File]::Open("$journalPath.lock",'OpenOrCreate','ReadWrite','None')
    if(Test-Path $journalPath){throw 'A change journal already exists beside this input. Preserve that evidence and use a new input/output folder for another execution.'}
    Write-TpeDurableJson $journalPath $journal
}
foreach($raInput in $inputData.resourceAccounts){
    $upn=[string]$raInput.userPrincipalName;$phone=[string]$raInput.phoneAssignment.phoneNumber
    Write-Host "$phone -> $upn ($($raInput.phoneAssignment.phoneNumberType))"
    $existing=if($raInput.operation -eq 'Create'){
        @(Get-CsOnlineApplicationInstance -ErrorAction Stop | Where-Object UserPrincipalName -EQ $upn) | Select-Object -First 1
    }else{Get-CsOnlineApplicationInstance -Identity $upn -ErrorAction Stop}
    if($raInput.operation -eq 'Create' -and $existing){throw "Resource Account already exists but operation=Create: $upn"}
    if($raInput.operation -in @('Reuse','Update') -and -not $existing){throw "Resource Account does not exist but operation=$($raInput.operation): $upn"}
    if($existing -and $raInput.objectId -and ([guid]$existing.ObjectId -ne [guid]$raInput.objectId)){throw "Resource Account objectId mismatch: $upn"}
    $firstAction=$script:actions.Count
    $createdInRun=-not [bool]$existing

    if(!$existing){
        if(Invoke-TpeAction $upn 'Create TPE Resource Account' {
            New-CsOnlineApplicationInstance -UserPrincipalName $upn -DisplayName $raInput.displayName -ApplicationId $raInput.applicationId|Out-Null
            $null=Wait-ApplicationInstance $upn
        } -Type CreateResourceAccount -Context ([ordered]@{Target=$upn})){$existing=Wait-ApplicationInstance $upn}
    }
    $skip=if(-not $existing -and $Execute){'Resource Account does not exist yet'}else{$null}
    $context=[ordered]@{
        Target=$upn;ObjectId=if($existing){([string]$existing.ObjectId).ToLowerInvariant()}else{[string]$raInput.objectId}
        CreatedInRun=$createdInRun;ApplicationId=[string]$raInput.applicationId;AcsResourceId=[string]$raInput.acsImmutableResourceId
    }
    $null=Invoke-TpeAction $upn 'Associate application and ACS resource' {
        Set-CsOnlineApplicationInstance -Identity $context.ObjectId -ApplicationId $raInput.applicationId -AcsResourceId $raInput.acsImmutableResourceId|Out-Null
    } $skip -Type Association -Context $context
    $null=Invoke-TpeAction $upn 'Synchronize application instance' {
        Sync-CsOnlineApplicationInstance -ObjectId $existing.ObjectId -ApplicationId $raInput.applicationId|Out-Null
    } $skip -Type Synchronize -Context $context
    if($raInput.phoneAssignment.assignmentMode -eq 'Assign'){
        $numberContext=if($runMode -eq 'Execute' -and !$skip){
            New-TpeNumberContext -Target $upn -ObjectId $context.ObjectId -CreatedInRun $createdInRun `
                -Number $phone -NumberType $raInput.phoneAssignment.phoneNumberType -LocationId ([string]$raInput.phoneAssignment.emergencyLocationId)
        }else{$context}
        $null=Invoke-TpeAction $upn "Assign $phone" {
            $assign=@{Identity=$context.ObjectId;PhoneNumber=$phone;PhoneNumberType=[string]$raInput.phoneAssignment.phoneNumberType}
            if($raInput.phoneAssignment.emergencyLocationId){$assign.LocationId=[string]$raInput.phoneAssignment.emergencyLocationId}
            Set-CsPhoneNumberAssignment @assign|Out-Null
        } $skip -Type NumberAssignment -Context $numberContext
    }
    if($raInput.phoneAssignment.voiceRoutingPolicy){
        $null=Invoke-TpeAction $upn "Grant voice routing policy $($raInput.phoneAssignment.voiceRoutingPolicy)" {
            Grant-CsOnlineVoiceRoutingPolicy -Identity $context.ObjectId -PolicyName $raInput.phoneAssignment.voiceRoutingPolicy
        } $skip -Type VoiceRoutingPolicy -Context ([ordered]@{
            Target=$upn;ObjectId=$context.ObjectId;CreatedInRun=$createdInRun;PolicyName=[string]$raInput.phoneAssignment.voiceRoutingPolicy
        })
    }
    $raActions=@($script:actions | Select-Object -Skip $firstAction)
    $result.Add([pscustomobject]@{UserPrincipalName=$upn;ObjectId=if($existing){$existing.ObjectId}else{$raInput.objectId};ApplicationId=$raInput.applicationId;AcsResourceId=$raInput.acsImmutableResourceId;PhoneNumber=$phone;PhoneNumberType=$raInput.phoneAssignment.phoneNumberType;Operation=$raInput.operation;RunMode=$runMode;Executed=[bool](@($raActions|Where-Object State -EQ 'Done').Count);Actions=(($raActions|ForEach-Object{"$($_.Action): $($_.State)"}) -join '; ')})
}

$eg=Get-EventGridSubscriptionState $inputData
Write-Host "Event Grid status: $($eg.Status)"
if($inputData.eventGrid.deliveryMode -eq 'EventGrid' -and $inputData.eventGrid.subscriptionMode -eq 'CreateIfMissing' -and $eg.Status -eq 'Missing'){
    $null=Invoke-TpeAction $inputData.eventGrid.subscriptionName 'Create Event Grid IncomingCall subscription' {New-RequestedEventGridSubscription $inputData|Out-Null} `
        -Type CreateEventGridSubscription -Context ([ordered]@{
            Target=[string]$inputData.eventGrid.subscriptionName;SubscriptionName=[string]$inputData.eventGrid.subscriptionName;ResourceId=[string]$inputData.acs.azureResourceId
        })
}
if($inputData.eventGrid.subscriptionMode -eq 'UpdateExisting' -and $eg.Status -ne 'Valid'){throw 'UpdateExisting is intentionally blocked in this release. Review ownership and use an approved dedicated update workflow.'}

$outDir=Split-Path (Resolve-Path $InputPath).Path -Parent
$result|Export-Csv (Join-Path $outDir 'Teams-TPE-Provisioning-Result.csv') -NoTypeInformation -WhatIf:$false -Confirm:$false
[ordered]@{InputPath=(Resolve-Path $InputPath).Path;InputSha256=(Get-FileHash $InputPath -Algorithm SHA256).Hash;WorkloadMode=$inputData.workloadMode;PlanId=$inputData.changeApproval.planId;ChangeReference=$inputData.changeApproval.changeReference;RunMode=$runMode;Executed=[bool](@($script:actions|Where-Object State -EQ 'Done').Count);Actions=@($script:actions);EventGridStatus=$eg.Status;CompletedAtUtc=(Get-Date).ToUniversalTime().ToString('o')}|ConvertTo-Json -Depth 5|Set-Content (Join-Path $outDir 'Teams-TPE-Provisioning-Audit.json') -Encoding utf8 -WhatIf:$false -Confirm:$false
Write-Host 'Provisioning workflow completed. The input SHA-256 was recorded in the audit file.' -ForegroundColor Green
Write-Warning 'License assignment, Teams Extension access assignment, endpoint handshake, IncomingCall test, and D365 binding remain separately validated gates unless implemented by an approved downstream workflow.'
}
finally { if($journalLock){$journalLock.Dispose()} }
