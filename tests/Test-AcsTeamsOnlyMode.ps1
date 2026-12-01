#requires -Version 7.2
$ErrorActionPreference='Stop'
Import-Module "$PSScriptRoot/../src/MigrationToolkit.psm1" -Force
# Production HTTP functions are not invoked. This test uses an in-memory ACS inventory.
$acs=[pscustomobject]@{
 PurchasedNumbers=@([pscustomobject]@{phoneNumber='+12065550100'})
 Sip=[pscustomobject]@{routes=@([pscustomobject]@{numberPattern='^\+12065550200$';name='DR'} )}
}
# Invoke private function within the module scope.
$module=Get-Module MigrationToolkit
$result=& $module { param($a) @(New-Reconciliation -ACSInventory $a -D365Records @() -D365Enabled $false) } $acs
if($result.Count -ne 2){throw "Expected 2 numbers; got $($result.Count)"}
foreach($n in $result){
 if($n.D365Status -ne 'NotApplicable'){throw "Unexpected D365 status: $($n.D365Status)"}
 if($n.BlockingIssue -eq 'Missing from D365'){throw 'False D365 blocker detected.'}
}
if(@($result|Where-Object SourceModel -eq 'ACS Direct Offer').Count -ne 1){throw 'Direct Offer classification failed.'}
if(@($result|Where-Object SourceModel -eq 'ACS Direct Routing').Count -ne 1){throw 'Direct Routing classification failed.'}
Write-Host 'ACS-to-Teams-only reconciliation test passed.' -ForegroundColor Green
