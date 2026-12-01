# Execution Runbook v7

## Purpose

This runbook governs the customer-approved provisioning of Teams Phone Extensibility configuration generated from the migration assessment. The write phase uses `tpe-provisioning-input.json` as its single authoritative source.

## Change boundary

The provisioning command must not read configuration values from:

- `config.json`
- `Migration-Plan.json`
- Assessment CSV files
- Environment variables
- Interactive responses other than standard PowerShell confirmation

The operator may use only these runtime controls:

```text
-InputPath
-SchemaPath
-Execute
-Confirm
-WhatIf
```

## Roles

| Role | Required approval or action |
|---|---|
| Change owner | Approves plan, file hash, and execution window |
| Teams telephony administrator | Runs or supervises Teams provisioning |
| Application owner | Confirms ApplicationId and endpoint readiness |
| ACS administrator | Confirms ACS endpoint and immutable ID |
| Numbering owner | Confirms number availability and PSTN type |
| Network/SBC owner | Confirms Direct Routing policy and SBC readiness |
| D365 owner | Confirms post-validation D365 binding |
| Security owner | Reviews privileges and audit evidence |

## Stage 0: Freeze the approved input

1. Copy the sample input to a customer-controlled location.
2. Populate all customer values.
3. Validate it with `Test-TpeProvisioningInput.ps1`.
4. Calculate SHA-256.
5. Attach the input and hash to the change record.
6. Restrict modification rights to the approved operators.
7. Do not edit the file after approval.

Commands:

```powershell
./Test-TpeProvisioningInput.ps1 `
  -InputPath ./config/tpe-provisioning-input.json

Get-FileHash `
  ./config/tpe-provisioning-input.json `
  -Algorithm SHA256
```

### Stop conditions

Stop if:

- Schema validation fails
- Approval is absent or expired
- The hash differs from the approved hash
- Tenant, application, ACS, number, or Resource Account values are ambiguous
- Any Resource Account maps to a different application or ACS resource than the top-level input

## Stage 1: Pre-execution readiness review

### Resource Account

For every account, confirm:

- [ ] UPN is in the correct tenant and accepted domain
- [ ] Display name is approved
- [ ] Operation is `Create`, `Update`, or `Reuse` as intended
- [ ] Existing object ID matches when reusing an account
- [ ] Application ID belongs to the intended Call Automation or CCaaS application
- [ ] ACS immutable resource ID is correct
- [ ] Resource Account license capacity is available

### Phone assignment

Confirm:

- [ ] Number uses E.164 format
- [ ] Number is not assigned to another Teams object
- [ ] PSTN type is correct
- [ ] Calling Plan or Operator Connect migration is complete before assignment
- [ ] Direct Routing domain, gateway, route, and policy are ready
- [ ] Emergency location is populated where required

### Event Grid

Confirm:

- [ ] ACS Azure resource ID is correct
- [ ] Subscription name is uniquely owned
- [ ] Endpoint is public, HTTPS, and owned by the application team
- [ ] `Microsoft.Communication.IncomingCall` is included
- [ ] Retry policy is accepted
- [ ] Duplicate event delivery will not create competing call-answer attempts
- [ ] `ValidateExisting` is used unless creation was explicitly approved

### D365

Confirm:

- [ ] Environment URL is correct
- [ ] Phone-number record ID exists
- [ ] Workstream and queue IDs are correct
- [ ] Binding mode remains `ValidateOnly` unless Teams calling has been validated

## Stage 2: Preview

Run preview mode:

```powershell
./Invoke-TeamsTpeProvisioning.ps1 `
  -InputPath ./config/tpe-provisioning-input.json
```

Then run `WhatIf`:

```powershell
./Invoke-TeamsTpeProvisioning.ps1 `
  -InputPath ./config/tpe-provisioning-input.json `
  -Execute `
  -WhatIf
```

Review the console output against the approved input.

### Required peer review

A second administrator verifies:

- Tenant ID
- Plan and change references
- Application ID
- ACS resource ID
- Resource Account operation
- Number and phone-number type
- Voice Routing Policy
- Event Grid action

Record the review in the change ticket.

## Stage 3: Begin change window

1. Confirm application and telephony owners are available.
2. Confirm rollback contacts are present.
3. Confirm no conflicting number-migration or tenant changes are in progress.
4. Recalculate the input hash.
5. Confirm the hash matches the approved value.
6. Confirm the approval has not expired.
7. Capture current Teams and Event Grid state before execution.

Recommended evidence:

```powershell
Get-CsOnlineApplicationInstance -Identity "<ra-upn>"
Get-CsPhoneNumberAssignment -TelephoneNumber "<e164-number>"
Get-CsOnlineVoiceRoutingPolicy -Identity "<ra-upn>"
Get-AzEventGridSubscription `
  -SourceResourceId "<acs-azure-resource-id>" `
  -EventSubscriptionName "<subscription-name>"
```

Save the output securely.

## Stage 4: Execute

```powershell
./Invoke-TeamsTpeProvisioning.ps1 `
  -InputPath ./config/tpe-provisioning-input.json `
  -Execute `
  -Confirm
```

Read every confirmation prompt before accepting it.

The script will stop on mismatched Resource Account existence, object ID, application ID, ACS resource ID, approval, schema, or Event Grid ownership conditions.

## Stage 5: Verify Teams configuration

Review:

```text
Teams-TPE-Provisioning-Result.csv
Teams-TPE-Provisioning-Audit.json
```

Verify live state:

```powershell
Get-CsOnlineApplicationInstance -Identity "<ra-upn>"
Get-CsPhoneNumberAssignment -TelephoneNumber "<e164-number>"
Get-CsOnlineVoiceRoutingPolicy -Identity "<ra-upn>"
```

Confirm:

- [ ] Resource Account exists
- [ ] Object ID is recorded
- [ ] Application ID is correct
- [ ] ACS resource association is correct
- [ ] Number assignment is correct
- [ ] Number type is correct
- [ ] Voice Routing Policy is correct when applicable
- [ ] Emergency location is correct when applicable

## Stage 6: Complete external authorization gates

### Resource Account license

Confirm the Teams Phone Resource Account license is assigned and provisioning has completed. Do not infer license success from number assignment alone.

### Teams Extension access assignment

Create or validate the approved access assignment between the ACS resource and Resource Account object ID. Record the result and API response in the change evidence.

Do not proceed to production call validation if access assignment is missing.

## Stage 7: Validate Event Grid and application delivery

### Existing subscription

For `ValidateExisting`, confirm:

- Subscription exists
- Provisioning state is healthy
- Destination endpoint matches the authoritative input
- IncomingCall event type is included
- Filters do not unintentionally exclude the Resource Account

### New subscription

For `CreateIfMissing`, confirm:

- Only one intended subscription was created
- Endpoint validation completed
- No duplicate subscription will deliver the same event to another handler
- Dead-letter and monitoring decisions match customer policy

### Application-level test

Place a controlled inbound test call and verify:

1. Teams routes the number to the Resource Account.
2. ACS receives the Teams Extension call.
3. Event Grid emits `Microsoft.Communication.IncomingCall`.
4. The approved endpoint receives the event.
5. The application maps the recipient to the correct Resource Account.
6. The application answers, redirects, or rejects the call as expected.
7. Callback events are received and correlated.

Stop if more than one application attempts to answer the same call.

## Stage 8: Validate telephony

Run test cases applicable to the scenario:

- Inbound call
- Outbound call
- IVR and DTMF
- Queue entry and agent delivery
- Transfer and consult
- Recording
- Media streaming
- Caller ID
- Emergency calling
- Direct Routing failover
- Operator Connect or Calling Plan behavior

Record actual results rather than marking completion based solely on configuration.

## Stage 9: D365 binding

Only after Teams and application tests pass:

1. Confirm the D365 environment and record IDs again.
2. Back up the existing D365 phone-number record and relationships.
3. Apply the approved binding through the separate D365 workflow.
4. Synchronize D365.
5. Validate workstream and queue routing.
6. Repeat inbound and agent-delivery tests through D365.

The v7 Teams provisioning script does not perform this mutation automatically.

## Stage 10: Completion or rollback decision

### Completion criteria

- [ ] Authoritative input hash matches approval
- [ ] Teams Resource Account and assignment verified
- [ ] License verified
- [ ] Access assignment verified
- [ ] Event Grid delivery verified
- [ ] Application processed an IncomingCall successfully
- [ ] Required telephony tests passed
- [ ] D365 binding and routing passed, when applicable
- [ ] Evidence is attached to the change record

### Rollback triggers

Initiate rollback when:

- Application cannot receive or process IncomingCall events
- Calls route to the wrong application or Resource Account
- Number assignment is incorrect
- Direct Routing or emergency behavior fails
- D365 routes to the wrong workstream or queue
- Duplicate subscriptions cause competing handlers
- The approved window expires before validation completes

### Rollback actions

Rollback must follow the approved migration plan. Typical actions include:

1. Stop application traffic or disable the newly created Event Grid subscription if it is causing duplicate handling.
2. Remove the newly assigned Teams phone number when safe and approved.
3. Restore the prior routing or ACS state.
4. Restore the D365 backup if D365 was changed.
5. Preserve logs and audit files.
6. Record the rollback result and customer impact.

Do not release an ACS Direct Offer number as part of an unplanned rollback.

## Stage 11: Close the change

Attach:

- Approved authoritative input
- SHA-256 hash
- Change approval
- Pre-change evidence
- Provisioning result CSV
- Provisioning audit JSON
- Event Grid validation evidence
- Call test results
- D365 validation results
- Completion or rollback decision

Remove secrets before attaching artifacts.

Set follow-up dates for:

- Stabilization review
- Deferred cleanup
- ACS decommissioning review
- Credential rotation when required


## ACS-to-Teams-only mode

Set `D365.Enabled` to `false` to assess and plan a standalone ACS-to-Teams migration. In this mode, D365 authentication and topology queries are skipped, `D365Status` and the D365 global gate are reported as `NotApplicable`, and missing D365 records do not block number readiness. Use `workloadMode: ACS-Teams-Only` in the provisioning input and set `d365Binding` to `null` or omit it.
