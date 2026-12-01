# Customer Runbook: ACS and Dynamics 365 Contact Center Migration Assessment

## Purpose

Use this runbook to conduct a controlled, read-only assessment of ACS telephony used by Dynamics 365 Contact Center and prepare a migration plan for Microsoft Teams.

## Runbook roles

| Role | Required activity |
|---|---|
| Assessment operator | Configures and runs the toolkit |
| ACS administrator | Confirms ACS resource and number inventory |
| D365 administrator | Reviews topology and number mappings |
| Teams administrator | Reviews Teams readiness and Resource Accounts |
| Domain/DNS administrator | Resolves domain validation issues |
| SBC/network owner | Reviews gateway, DNS, certificate, and route readiness |
| Change owner | Approves migration scope and waves |

## Phase 0: Establish scope

Record:

- Customer name
- Microsoft 365 tenant ID
- ACS resource name and immutable resource ID
- Azure subscription ID
- D365 environment URL
- Countries and number types in scope
- Production and nonproduction environments
- Desired target model for each number group
- Assessment owner

Do not combine unrelated customer tenants or D365 environments in one run.

## Phase 1: Prepare a secure workstation

1. Use a customer-approved administrative workstation.
2. Install PowerShell 7.2 or later.
3. Extract the toolkit to a secured working folder.
4. Confirm that `config/config.json` is excluded from source control.
5. Confirm that the `output` folder is protected according to customer policy.

## Phase 2: Install prerequisites

Run:

```powershell
$PSVersionTable.PSVersion

Install-Module Microsoft.Graph -Scope CurrentUser
Install-Module MicrosoftTeams -Scope CurrentUser
Install-Module Az.Accounts -Scope CurrentUser
```

Validate:

```powershell
Get-Module Microsoft.Graph, MicrosoftTeams, Az.Accounts -ListAvailable |
  Select-Object Name, Version, Path
```

If organizational policy prevents module installation, stop and use the approved software-distribution process.

## Phase 3: Configure the assessment

Copy the sample configuration:

```powershell
Copy-Item ./config/config.sample.json ./config/config.json
```

Update the customer-specific values.

### Required checks

- [ ] Tenant ID is correct
- [ ] ACS endpoint belongs to the intended ACS resource
- [ ] ACS immutable resource ID is correct
- [ ] Subscription ID is correct
- [ ] D365 URL points to the intended environment
- [ ] Resource Account domain is appropriate for the destination tenant
- [ ] `ReadOnly` is `true`
- [ ] `AllowExecution` is `false`
- [ ] `ReleaseFromACSBeforeMove` is `false`

Never store a real access key in `config.sample.json`.

## Phase 4: Authenticate

Run:

```powershell
Connect-AzAccount -Tenant "<tenant-id>"
Get-AzContext
```

Confirm that the displayed tenant and account are correct.

The assessment may request Microsoft Graph and Microsoft Teams authentication. Confirm that each prompt targets the same tenant.

### Stop condition

Stop if authentication resolves to a different tenant or if the operator is asked to grant unexpected write permissions.

## Phase 5: Run the assessment

```powershell
./Invoke-MigrationAssessment.ps1 `
  -ConfigPath ./config/config.json `
  -Mode Plan
```

Record:

- Start time
- Operator
- Toolkit version
- Configuration file location
- Output folder name
- Any warnings or failed datasets

## Phase 6: Confirm the safety result

After completion, verify that the console states the assessment was read-only.

Review `Assessment-Summary.json` and confirm:

```json
"ReadOnly": true
```

Review `Migration-Plan.json` and confirm:

```json
"ExecutionAllowed": false
```

If either condition is absent or false, do not use the results until the tool has been reviewed.

## Phase 7: Review collection health

Open:

- `D365-Topology-Status.csv`
- `Teams-Readiness-Status.csv`

For every failed dataset:

1. Record the dataset name.
2. Record the sanitized error.
3. Determine whether the failure is caused by permissions, connectivity, module compatibility, or Dataverse schema differences.
4. Do not mark dependent numbers as ready until the missing evidence is resolved.

A partially completed run can still be useful, but it must not be represented as a complete assessment.

## Phase 8: Review number reconciliation

Open `Number-Reconciliation.csv`.

For each number, verify:

- [ ] Number is expected and in scope
- [ ] Source model is correct
- [ ] ACS purchased inventory evidence is correct
- [ ] ACS Direct Routing route evidence is correct
- [ ] D365 record is present
- [ ] Target model is appropriate
- [ ] Blocking issues are accurate

### Required handling

| Finding | Action |
|---|---|
| Direct Offer confirmed | Include in Direct Offer migration package |
| Direct Routing confirmed | Continue to domain, gateway, and route readiness |
| Unknown | Investigate manually and keep blocked |
| ACS number missing from D365 | Confirm whether it is unused or belongs to another workload |
| D365 number missing from ACS evidence | Confirm resource, route, or historical configuration |
| Conflicting evidence | Do not automate; escalate for review |

## Phase 9: Review domain and FQDN readiness

Open `Domain-And-FQDN-Readiness.csv`.

For every ACS SBC FQDN, review:

- Required domain
- Domain registration status
- Domain verification status
- Existing Teams PSTN gateway
- FQDN collision status

### Missing or unverified domain

Provide `Customer-Domain-Steps.md` to the domain and DNS administrators.

After they complete verification:

1. Confirm the domain is verified in Microsoft 365.
2. Rerun the complete assessment.
3. Do not manually overwrite the original result to show the domain as ready.

### Existing Teams gateway

Determine whether it is:

- The intended destination gateway
- An earlier test object
- A production conflict
- An object owned by another project

Do not delete or modify the gateway during assessment.

## Phase 10: Review Teams readiness

Review:

- Resource Accounts
- Phone-number assignments
- PSTN gateways
- Voice routes
- Voice routing policies
- Emergency locations
- Resource Account license capacity

Confirm:

- [ ] Each number has one intended Resource Account
- [ ] Resource Account UPNs do not conflict
- [ ] Sufficient Teams Phone Resource Account licenses are available
- [ ] Numbers are not unexpectedly assigned
- [ ] Emergency locations exist where required
- [ ] Direct Routing policies and routes are understood

An inventory finding is not permission to change the object.

## Phase 11: Review D365 topology

Review the D365 JSON exports and confirm:

- Phone-number record
- Workstream
- Queue
- Communication provider setting
- Route information
- Existing Resource Account association

Ask the D365 owner to validate the number-to-workstream-to-queue mapping before approving the plan.

## Phase 12: Prepare the Direct Offer package

Open `DirectOffer-Porting-Package.csv`.

Complete missing fields, including:

- Number origin
- Target Teams number type
- Intended capability
- Destination Resource Account
- Requested cutover date
- Customer notes

Confirm:

```text
ReleaseFromACSBeforeMove = NO
```

The worksheet prepares the request but does not submit it. Track the external request separately and update the migration plan only after the schedule is confirmed.

## Phase 13: Review the migration plan

Open `Migration-Plan.csv` for business review and `Migration-Plan.json` for structured validation.

For every row:

- [ ] Correct migration wave
- [ ] Correct source and target model
- [ ] Correct D365 environment and record
- [ ] Correct workstream and queue
- [ ] Correct target Resource Account
- [ ] Correct emergency location
- [ ] Correct Direct Routing strategy or Direct Offer status
- [ ] Blockers are resolved or formally accepted
- [ ] Validation tests have owners
- [ ] Rollback checkpoint is meaningful
- [ ] Cleanup delay meets customer policy

Keep the pilot small and representative. Include at least one number from each major configuration archetype when practical.

## Phase 14: Approval and handoff

Use `Approval-Checklist.template.md`.

Required approvals should include:

- Customer change owner
- D365 Contact Center owner
- Teams telephony owner
- SBC/network owner for Direct Routing
- Numbering operations owner for Direct Offer

The output of this runbook is an approved plan, not an executed migration.

## Phase 15: Preserve evidence

Retain according to customer policy:

- Sanitized configuration without secrets
- Assessment output folder
- Approved migration plan
- Approval record
- Domain verification evidence
- Porting or migration request reference
- Identified blockers and owners

Do not retain access tokens or ACS keys in the evidence package.

## Troubleshooting

### No ACS numbers are returned

Check:

- ACS endpoint
- Access key
- Resource selection
- Network access
- Phone-number API version

Do not assume that zero means the customer has no numbers until access and resource identity are confirmed.

### Direct Routing configuration cannot be read

Check:

- Whether the ACS resource actually uses Direct Routing
- ACS access credential
- API version compatibility
- Whether the configuration exists in a different ACS resource

A missing Direct Routing response must not cause purchased Direct Offer numbers to be discarded.

### D365 dataset fails

Check:

- Correct environment URL
- Dataverse read permissions
- Installed solution/version
- Entity-set and relationship availability

Keep the dataset status as failed until corrected.

### Teams inventory fails

Check:

- Teams PowerShell module version
- Teams administrator role
- Tenant context
- Command availability
- Service connectivity

### Domain appears verified but the tool reports missing

Check the exact required domain. A parent domain and a deeper subdomain might not be interchangeable for the SBC configuration. Rerun after confirming the exact domain in Microsoft 365.

### Number is already assigned in Teams

Do not overwrite the assignment. Confirm the assigned object, number type, environment, and project owner before deciding whether the assignment is expected.

## Exit criteria

The assessment is ready for formal migration design only when:

- All required datasets completed successfully or have approved compensating evidence
- Every selected number has exactly one source classification
- Every number has one intended target model and Resource Account
- Required domains are verified
- FQDN conflicts are resolved
- Teams licenses and emergency locations are ready
- Direct Offer moves are scheduled through the supported process
- Validation and rollback plans are approved
- `ExecutionAllowed` remains `false` in the assessment artifact

## Phase 16: Optional approved Teams provisioning

This phase makes tenant changes. Run the command without `-Execute` first and review the preview with the customer.

1. Populate `Tpe.ApplicationId`, `Tpe.AcsImmutableResourceId`, and the Event Grid metadata in `config.json`.
2. Mark the reviewed plan `Approved`, complete all approval records, and set `Migration.AllowExecution` to `true` only for the approved change window.
3. Run preview mode and compare every Resource Account, number, target PSTN type, application ID, and ACS resource ID with the signed plan.
4. Run execution mode with `-Execute -Confirm` and enter the exact plan ID as `-ApprovalId`.
5. Review `Teams-TPE-Provisioning-Result.csv`.
6. Verify the Resource Account license and PSTN connectivity.
7. Complete or verify the ACS Teams Extension access assignment and server-side consent.
8. Verify that an Event Grid subscription for `Microsoft.Communication.IncomingCall` delivers to the intended application endpoint.
9. For D365 Contact Center, sync the Teams number into the correct environment and bind it to the intended workstream.
10. Run inbound, outbound, IVR, queue, transfer, recording, media, and emergency tests approved for the deployment.

### Event Grid decision

Do not create a second subscription automatically when the existing Call Automation application already has a healthy `IncomingCall` subscription on the same linked ACS resource. Create or update a subscription only when discovery proves it is missing, disabled, points to the wrong endpoint, or lacks the required event type. Do not use a broad subscription when multiple applications share the ACS resource unless ownership and filtering are explicitly designed and tested.
