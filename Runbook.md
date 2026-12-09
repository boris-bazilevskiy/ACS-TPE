# Customer runbook: ACS to Teams Phone Extensibility

**Operational companion to [README.md](README.md) | Toolkit v9-aligned**

Use this runbook to operate a controlled migration. Assessment is **read-only**; the separate approved provisioning phase can change Teams and Event Grid. A `Ready` assessment result is **not** approval to execute.

## Change record

| Required field | Value / owner |
|---|---|
| Customer, tenant ID and environment | |
| Workload: ACS + D365 / ACS-to-Teams-only | |
| ACS resource ARM ID and immutable resource ID | |
| Numbers, source types and intended Teams PSTN models | |
| D365 environment (if enabled) | |
| Application ID and application owner | |
| Teams / ACS / numbering / SBC / D365 owners | |
| Change ticket, owner and approved window | |
| Approved provisioning input SHA-256 | |
| Pilot wave, test owner and rollback checkpoint | |

## Gate 0. Prepare and protect

- [ ] Select one scenario. ACS + D365 uses `config/config.sample.json`; ACS-only uses `config/config.acs-teams-only.sample.json`.
- [ ] Confirm PowerShell 7.2+, modules, access and workstation setup in the README.
- [ ] Confirm least-privilege ACS, Microsoft 365, Teams and optional D365 read permissions; identify Teams change and Event Grid owners.
- [ ] Keep `Assessment.ReadOnly = true`, `Migration.AllowExecution = false`, `Porting.ReleaseFromACSBeforeMove = false` in assessment configuration.
- [ ] Secure `config/config.json` (ACS key) and `output/` evidence. Do not combine unrelated customer tenants.

**Stop:** Wrong tenant, unexpected write scope or unapproved permissions.

### ACS resource identifiers

The toolkit uses two different identifiers. They are not interchangeable.

| Identifier | Format | Used for |
|---|---|---|
| `acs.immutableResourceId` (provisioning input) | Immutable GUID of the ACS resource | Teams Phone Extensibility association (also `resourceAccounts[].acsImmutableResourceId`) and migration records |
| `acs.azureResourceId` (provisioning input) | Full Azure Resource Manager resource path | Azure management operations, including Event Grid |

## Gate 1. Assess

From the toolkit root, **choose one**:

```powershell
# ACS + D365
Copy-Item ./config/config.sample.json ./config/config.json
# OR ACS-only, instead:
# Copy-Item ./config/config.acs-teams-only.sample.json ./config/config.json
```

Edit the complete sample for the customer. In ACS-only mode, set `D365.Enabled = false`; in D365 mode set it to `true` and enter the intended environment URL.

```powershell
Connect-AzAccount -Tenant '<customer-tenant-guid>'
Get-AzContext
./Invoke-MigrationAssessment.ps1 -ConfigPath ./config/config.json -Mode Plan
```

- [ ] Record operator, time, toolkit version, warnings and `output/<timestamp>/` path.
- [ ] Check `Assessment-Summary.json` for read-only status.
- [ ] Check `Migration-Plan.json` for `ExecutionAllowed = false`.
- [ ] Stop if either safety marker is absent or unexpected.

## Gate 2. Review assessment and resolve blockers

| Artifact | Required review |
|---|---|
| `Teams-Readiness-Status.csv` | Collection succeeded; inspect Resource Accounts, assignments, license capacity, emergency locations, gateways, routes and policies |
| `D365-Topology-Status.csv` | Collection succeeded in D365 mode; `NotApplicable` in ACS-only mode |
| `Number-Reconciliation.csv` | Each number has one supported source classification and intended target; investigate `Unknown` source models, any `BlockingIssue` and conflicts |
| `Customer-Domain-Steps.md` | Send to the domain/DNS owner; lists the Microsoft 365 domain verification steps for each unverified required domain |
| `Domain-And-FQDN-Readiness.csv` | Verify exact Microsoft 365 domains, SBC FQDN, DNS/certificates, gateways and collisions for Direct Routing |
| `DirectOffer-Porting-Package.csv` | Complete number-move preparation; submit and track migration separately; never release ACS number early |
| `Migration-Plan.csv` / `.json` | Confirm wave, target Resource Account, PSTN type, blockers, owner, validation and rollback checkpoint |

- [ ] Failed datasets are investigated; missing evidence is not assumed successful.
- [ ] D365 owner verifies phone number → workstream → queue/provider mapping **only if D365 is enabled**.
- [ ] Numbering owner confirms Direct Offer move eligibility and schedule; no automatic number migration is assumed.
- [ ] SBC/DNS owner confirms Direct Routing strategy and domain/gateway readiness; do not disable production ACS trunks from a draft plan.
- [ ] Teams owner confirms the number is not unexpectedly assigned elsewhere and that licenses/emergency prerequisites are ready.
- [ ] Resolve blockers, rerun assessment and retain original evidence; never edit output CSVs to manufacture readiness.
- [ ] Choose a small representative pilot and obtain migration-plan approval.

**Stop:** Unknown number ownership, unresolved assignments, unverified required domain, failed essential dataset or missing number-migration coordination.

## Gate 3. Create and approve the single provisioning input

**Choose one** template:

```powershell
# ACS + D365
Copy-Item ./templates/tpe-provisioning-input.sample.json ./config/tpe-provisioning-input.json
# OR ACS-only, instead:
# Copy-Item ./templates/tpe-provisioning-input.acs-teams-only.sample.json ./config/tpe-provisioning-input.json
```

Have a second administrator review **all** of the following:

- [ ] `tenantId`, `changeApproval.planId`, `changeReference`, `status: Approved`, approver and actual approved change window. `expiresAtUtc` is optional metadata and is not enforced by the toolkit.
- [ ] `application.applicationId` is the actual customer Call Automation/CCaaS application ID, not a Teams Auto Attendant or Call Queue application ID.
- [ ] `acs.immutableResourceId` is the TPE association identifier and `acs.azureResourceId` is the **different** Azure ARM path for Event Grid.
- [ ] Each Resource Account UPN, operation (`Create`, `Reuse`, `Update`), and existing `objectId` for reuse.
- [ ] Per-account application ID and ACS immutable ID match the top-level values.
- [ ] E.164 number, `phoneNumberType` (`DirectRouting`, `CallingPlan`, or `OperatorConnect` where appropriate), assignment mode, emergency location and voice routing policy.
- [ ] Event Grid ownership, HTTPS endpoint, subscription, `Microsoft.Communication.IncomingCall` event type and `subscriptionMode`. Prefer `ValidateExisting`; use `CreateIfMissing` only when approved. The script does **not** update existing subscriptions.
- [ ] ACS-only: `workloadMode: "ACS-Teams-Only"` and `d365Binding: null` or omitted for every account. D365 binding is otherwise a separate downstream action.

```powershell
./Test-TpeProvisioningInput.ps1 -InputPath ./config/tpe-provisioning-input.json
Get-FileHash ./config/tpe-provisioning-input.json -Algorithm SHA256
```

Attach the exact input and SHA-256 to the change record; restrict edits. **Any change requires reapproval.** The validation helper checks JSON and JSON Schema when `Test-Json` exists, not live number availability or all business conditions.

**Stop:** Invalid schema, missing approval, inconsistent IDs or unapproved hash. Past `expiresAtUtc` dates do not block Preview, WhatIf or Execute; confirm the actual authorization and change window with the change owner.

## Gate 4. Preview and preflight

```powershell
./Invoke-TeamsTpeProvisioning.ps1 -InputPath ./config/tpe-provisioning-input.json
./Invoke-TeamsTpeProvisioning.ps1 -InputPath ./config/tpe-provisioning-input.json -Execute -WhatIf
```

- [ ] Peer-review every Resource Account, application/ACS ID, number, PSTN type, routing policy and Event Grid action against approved input.
- [ ] Confirm correct tenant and number readiness. Calling Plan/Operator Connect number preparation and any Direct Offer move must be completed through their separate supported process before assignment.
- [ ] Confirm Teams Phone Resource Account license availability, Direct Routing readiness, emergency requirements and Event Grid endpoint ownership.
- [ ] Avoid duplicate IncomingCall subscriptions or competing application handlers.
- [ ] Capture pre-change Teams and Event Grid state; confirm application, Teams, numbering, SBC and rollback contacts are available.

Example read-only inspection commands (replace placeholders; check parameters for your installed modules):

```powershell
Get-CsOnlineApplicationInstance -Identity '<resource-account-upn>'
Get-CsPhoneNumberAssignment -TelephoneNumber '<+E164-number>'
Get-AzEventGridSubscription -SourceResourceId '<ACS-ARM-resource-id>' -EventSubscriptionName '<subscription-name>'
```

**Important:** `-Execute -WhatIf` writes a result CSV with `RunMode=WhatIf`, `Executed=False` and per-step `WhatIf` states. Even after a real run, the result files are not proof of a change; verify live state.

## Gate 5. Execute the approved change

- [ ] Recalculate the SHA-256 and compare it exactly with the approved hash.
- [ ] Confirm the approval window is open, rollback plan is ready, and no conflicting changes are underway.

```powershell
Get-FileHash ./config/tpe-provisioning-input.json -Algorithm SHA256
./Invoke-TeamsTpeProvisioning.ps1 -InputPath ./config/tpe-provisioning-input.json -Execute -Confirm
```

Read each confirmation. Do not edit the input during the change. Evidence is written **next to the input**, usually `config/`:

- `Teams-TPE-Provisioning-Result.csv`
- `Teams-TPE-Provisioning-Audit.json` (input SHA-256, plan/change IDs, execution state, Event Grid state and timestamp)
- `Teams-TPE-Change-Journal.json` (before/desired/observed state, persisted before each actual write, including incomplete/failed steps)

Preserve the journal even when the script fails before writing its final CSV/audit. A new CLI execution must use an input in a new folder; existing change journals are not overwritten.

## Gate 6. Verify external gates and real calls

- [ ] Resource Account exists with correct object ID, application ID and ACS association.
- [ ] Number, PSTN type, routing policy and emergency location match the approved input.
- [ ] **Separately assign/verify** Teams Phone Resource Account license; script does not assign it.
- [ ] **Separately create/verify** ACS Teams Extension access assignment and required authorization; script does not create it.
- [ ] Event Grid subscription is healthy, endpoint matches, IncomingCall event type is included, and filters/ownership do not cause missed or duplicate delivery.
- [ ] Validate actual IncomingCall delivery to the intended application, recipient mapping, call answer/redirect/reject and correlated callbacks.
- [ ] Run applicable inbound/outbound PSTN, IVR/DTMF, queue/agent, consult/transfer, recording, media, caller ID, emergency and SBC failover tests.
- [ ] **D365 mode only:** After Teams and application validation, back up D365 records, apply the separately approved binding, synchronize and retest workstream/queue and agent delivery.
- [ ] **ACS-only:** D365 steps are NotApplicable.

The provisioning script does not prove Event Grid endpoint handshake or real call delivery. A successful script exit is not a successful cutover.

**Stop/rollback:** Wrong Resource Account/application, missing IncomingCall, competing handlers, incorrect number assignment, PSTN/emergency failure or wrong D365 workstream/queue.

## Gate 7. Go/no-go and close

**Go:** Only when approved hash matches, Teams assignment/license and ACS access assignment are verified, Event Grid and real calls work, and applicable D365 tests pass.

**No-go:** Follow the **approved scenario-specific** rollback plan. Depending on actual changes, restore routing/number assignments, stop a duplicate handler, disable an incorrectly created Event Grid subscription or restore backed-up D365 bindings. Coordinate with numbering/carrier owners; reversing a number migration is not guaranteed to be immediate. **Do not release ACS Direct Offer numbers during ad hoc rollback.**

For executions with a change journal:

- [ ] Stop competing changes; preserve the complete original execution folder.
- [ ] In the web UI, open the Execute run and select **Preview rollback**, including after a failed/interrupted run. Review original/live/expected states, conflicts and manual work. Alternatively, use the [CLI rollback workflow](README.md#explicit-rollback).
- [ ] Obtain separate approval for the exact rollback-preview hash. Select **Execute reviewed rollback**, acknowledge scope and type `ROLLBACK <exact-tenant-id>`.
- [ ] Inspect each restoration outcome. The tool reverses eligible existing-account changes in dependency order, checks live drift and retains new accounts. Empty-association clearing, Event Grid cleanup, complex/third-party number ownership and external gates remain manual.
- [ ] If interrupted or `NeedsAttention`, preserve the cumulative rollback journal, resolve blockers and create a fresh rollback preview to resume. Never edit saved evidence or delete journals to bypass drift checks.
- [ ] Verify restored Teams state, number/location/routing behavior and actual calls; complete scenario-specific carrier/ACS, Event Grid, D365, license/access and application work separately.

No automatic rollback runs on failure. Older runs without before-state journals remain manual-only. Rehearse recovery in a non-production tenant before production use; offline tests do not certify tenant/module behavior.

Attach sanitized evidence to the change record:

- [ ] Approved plan, provisioning input and SHA-256
- [ ] Assessment results, blocker resolutions and pre-change state
- [ ] Provisioning result and audit files
- [ ] Original change journal, rollback previews/hashes, cumulative rollback journal and per-attempt results if recovery was used
- [ ] Teams license, ACS access assignment and Event Grid verification
- [ ] Actual call tests, D365 tests if applicable, go/no-go and customer sign-off
- [ ] Stabilization monitoring, deferred cleanup and rollback/credential follow-up

## Troubleshooting

| Symptom | First check |
|---|---|
| No ACS numbers | Endpoint, credential, resource selection, API compatibility and permissions; do not assume empty inventory |
| Direct Routing data missing | ACS resource, SBC/routes, API and credential; preserve separate Direct Offer evidence |
| D365 dataset failed | Environment URL, Dataverse read rights and schema/solution; do not mark Ready |
| Teams inventory fails | Tenant, module/cmdlet availability, role and service connectivity |
| Domain mismatch | Verify exact required domain and rerun; do not edit output CSV |
| Number already assigned | Identify existing object and owner; do not overwrite blindly |
| Event Grid endpoint/subscription mismatch | Verify ownership and filters; `UpdateExisting` is not automated |
| Real call fails | Verify license, ACS access assignment, number/routing, Event Grid and application logs |

## Security and provenance

Sanitize support packages. Do not share ACS keys, tokens, application secrets, certificates, callback secrets or unnecessary caller/agent data. Include toolkit version, affected resource/number, input hash, relevant assessment statuses, result/audit files and sanitized errors.

This runbook and README consolidate the four supplied v7 Markdown documents and align with the available **v9** toolkit source listing and administrator guide. They supersede older instructions that used `config.json`, `Migration.AllowExecution = true` or `-ApprovalId` for provisioning. They have **not** been validated by executing the scripts against a customer tenant; inspect the actual delivered package before production use.
