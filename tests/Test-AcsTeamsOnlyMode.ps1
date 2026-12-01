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
# SIP route patterns are outbound routing rules, not number inventory: only purchased numbers are expected.
if($result.Count -ne 1){throw "Expected 1 number; got $($result.Count)"}
foreach($n in $result){
 if($n.D365Status -ne 'NotApplicable'){throw "Unexpected D365 status: $($n.D365Status)"}
 if($n.BlockingIssue -eq 'Missing from D365'){throw 'False D365 blocker detected.'}
}
if($result[0].PhoneNumber -ne '+12065550100'){throw "Unexpected number: $($result[0].PhoneNumber)"}
if($result[0].SourceModel -ne 'ACS Direct Offer'){throw 'Direct Offer classification failed.'}
Write-Host 'ACS-to-Teams-only reconciliation test passed.' -ForegroundColor Green
