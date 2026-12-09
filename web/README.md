# Web UI user guide

[Back to the toolkit README](../README.md) | [Execution runbook](../Runbook.md)

The local web UI supports read-only assessments, assessment configuration, and separately approved Teams Phone Extensibility provisioning. This guide describes the current fields and actions, including settings that are recorded but are **not automated**.

## Contents

- [Start, sign in and stop](#start-sign-in-and-stop)
- [Navigation and safety](#navigation-and-safety)
- [Configurations: steps and field reference](#configurations-steps-and-field-reference)
- [Assessments: steps and results](#assessments-steps-and-results)
- [Migrations: steps and actions](#migrations-steps-and-actions)
- [Migration Basic fields](#migration-basic-fields)
- [Migration JSON-only fields](#migration-json-only-fields)
- [Migration results and remaining work](#migration-results-and-remaining-work)
- [Rollback: steps and actions](#rollback-steps-and-actions)
- [Storage, security and troubleshooting](#storage-security-and-troubleshooting)

## Start, sign in and stop

### Requirements

Run PowerShell **7.2 or newer** from the toolkit root on an approved workstation. Install modules through your organization's approved package source:

| Module | Required for |
|---|---|
| `Pode` | The web server |
| `MicrosoftTeams` | Live Teams assessments and migration preview/WhatIf/execution |
| `Microsoft.Graph` | Microsoft 365 domain, directory and license assessment |
| `Az.Accounts` | D365 assessment authentication and migration runs using Event Grid |
| `Az.EventGrid` | Migration Event Grid checks and supported subscription creation |

For example:

```powershell
Install-Module Pode -Scope CurrentUser
.\web\Start-WebUI.ps1
```

See [toolkit preparation](../README.md#3-prepare) for the other module installation commands. Demo assessment generation needs no Teams, Graph or Azure connection.

The server opens your browser and prints an `Open:` link such as `http://127.0.0.1:8743/#token=...`. Use that complete link. The fragment contains the session access token; do not share it.

| Startup option | Meaning |
|---|---|
| No options | Port `8743`, browser opens; migration execution requires an approved successful preview and confirmation |
| `-Port 8750` | Use another local port |
| `-NoBrowser` | Print the link without opening a browser |

Normal startup supports assessment, preview and separately confirmed execution. Starting the server does not execute any migration; no additional startup flag or restart is required to proceed from preview to execution.

Stop the server with **Ctrl+C** in its terminal. A server restart creates a new token: open the newly printed link rather than reusing an old session link. Restart and refresh the browser after updating the toolkit.

Assessment sign-in uses the configuration's **Method**. Migration runs do **not** inherit that method: they connect to Teams with the provisioning tenant ID and, for Event Grid, connect to Azure with that tenant and the supplied subscription ID when present. Complete the sign-in prompts and verify the customer tenant.

## Navigation and safety

| Page or indicator | Purpose |
|---|---|
| **Assessments** | Start assessments and review existing read-only evidence |
| **Configurations** | Create and save assessment settings |
| **Migrations** | Prepare a separate provisioning input, preview it and optionally execute an approved preview |
| Header module badges | Installed module versions; amber indicates a missing module, not a failed tenant permission check |

Important boundaries:

- Assessment configs and migration-plan results do not authorize execution.
- Provisioning uses only its separate authoritative input, validated against the [provisioning schema](../schema/tpe-provisioning-input.schema.json).
- **Validate input**, **Run preview** and **Run WhatIf** make no tenant changes. Preview and WhatIf still sign in and read live state.
- **Execute tenant changes** can change Teams and supported Event Grid subscriptions. Rollback is separately previewed and confirmed, never automatic on failure.
- The server prevents overlapping assessment/migration starts through its shared run reservation. Do not run competing CLI or external migration operations against the same resources.
- A `Succeeded` process status or `Ready` readiness verdict is not change approval or proof of a working end-to-end migration.

## Configurations: steps and field reference

### Create and save a configuration

1. Open **Configurations**, then **New configuration**.
2. Select **Scenario**: **ACS + D365 Contact Center → Teams** or **ACS → Teams only**.
3. Enter **Name**, for example `contoso-prod`. Use letters, numbers, dots, dashes or underscores; the name must begin with a letter or number. The UI adds `.json` if needed and rejects reserved names, samples and existing files.
4. Select **Create**, fill the fields below, then select **Save**.
5. Resolve the **Fix before running** messages. **Configuration is ready to run** means the local configuration checks passed, not that credentials, roles or migration readiness have been verified.

**Cancel** closes the creation dialog without creating a file. The configuration list shows **Name**, **Customer**, **Scenario**, **Tenant**, **Ready to run**, and **Modified**; open a row to edit it.

### Customer and tenant

| Field | JSON setting | Meaning |
|---|---|---|
| Customer name | `Assessment.CustomerName` | Customer label for evidence |
| Engagement name | `Assessment.EngagementName` | Engagement/project label |
| Assessment owner | `Assessment.AssessmentOwner` | Responsible assessment owner |
| Tenant ID | `TenantId` | Customer Microsoft Entra tenant GUID; also needed for licensing-only runs |

### Sign-in

| Field | JSON setting | Meaning |
|---|---|---|
| Method | `Auth.Method` | `Interactive`: browser sign-in; `DeviceCode`: code shown in the log; `Certificate`: app-only authentication |
| Application (client) ID | `Auth.ClientId` | App registration used for certificate-based assessment authentication; shown for Certificate |
| Certificate thumbprint | `Auth.CertificateThumbprint` | Certificate in the local Windows certificate store; required with Certificate |

Use the approved read-only permissions and service roles for assessment. The assessment sign-in application ID is **not necessarily the migration's Call Automation/CCaaS application ID**.

### Azure Communication Services

| Field | JSON setting | Meaning |
|---|---|---|
| Endpoint | Endpoint portion of `ACS.ConnectionString` | ACS HTTPS endpoint, such as `https://contoso-acs.communication.azure.com/` |
| Access key | Access-key portion of `ACS.ConnectionString` | ACS credential, stored in the local config; after saving, leave blank to keep the stored key or paste a replacement |
| Immutable resource ID | `ACS.ImmutableResourceId` | ACS immutable ID used for the Teams Phone Extensibility association |
| Azure resource ID (ARM) | `ACS.AzureResourceId` | Full `/subscriptions/.../resourceGroups/.../providers/Microsoft.Communication/communicationServices/...` resource path |
| Subscription ID | `ACS.SubscriptionId` | Azure subscription containing the ACS resource |
| Phone numbers API version | `ACS.PhoneNumbersApiVersion` | API version used to query ACS phone numbers; start with the supplied sample |
| SIP routing API version | `ACS.SipRoutingApiVersion` | API version used to query ACS SIP routing; start with the supplied sample |

The immutable ID and ARM resource ID are different identifiers. **Plan** and **Assess** require ACS connection details; **Licensing only** does not.

### Dynamics 365

| Field | JSON setting | Meaning |
|---|---|---|
| D365 Contact Center is in scope | `D365.Enabled` | Enable D365 topology/number reconciliation; leave off for ACS-only |
| Environment URL | `D365.EnvironmentUrl` | Customer Dataverse environment URL, shown when D365 is enabled |
| Environment name | `D365.EnvironmentName` | Environment label |

### Licensing

| Field | JSON setting | Meaning |
|---|---|---|
| Run license checks with assessments | `Licensing.Enabled` | Include licensing in normal assessments; also depends on the configuration's Teams assessment being enabled |
| New Phone System users | `Licensing.AdditionalPhoneUsers` | Incremental users needing Phone System licenses, not total tenant users |
| New resource accounts | `Licensing.AdditionalResourceAccounts` | Explicit incremental count; blank derives it from assessed planned accounts when possible. A licensing-only run without a planned roster/count can leave demand unknown |
| Scan user license assignments | `Licensing.ScanUsers` | Read user license assignments to improve verification; no user roster is saved |
| Check existing Teams resource accounts | `Licensing.ScanResourceAccounts` | Read Teams Resource Accounts and compare existing license coverage |

License figures are indicative capacity, not purchasing advice. Unknown or skipped scans are not evidence of spare licenses. Resource-account license assignment is not automated by migration.

### Migration planning

| Field | JSON setting | Current behavior |
|---|---|---|
| Resource Account domain | `Migration.ResourceAccountDomain` | Domain used for proposed account UPNs |
| Resource Account prefix | `Migration.ResourceAccountPrefix` | Saved planning preference; the current plan generator still proposes `ra_<phone digits>@<domain>`, not this prefix |
| Default Direct Routing target | `Migration.DefaultDirectRoutingTarget` | Saved preference; current reconciliation proposes `Teams Direct Routing` for ACS Direct Routing |
| Default Direct Offer target | `Migration.DefaultDirectOfferTarget` | Saved preference; current reconciliation proposes `Teams Calling Plan` for ACS Direct Offer |
| Pilot number count | `Migration.PilotNumberCount` | Saved preference; the current generator labels the first row `Pilot` and remaining rows `Wave-1`, regardless of this count |
| Cleanup after (days) | `Migration.CleanupAfterDays` | Included in plan evidence; does not schedule or perform cleanup |

Review the generated plan rather than assuming every saved preference changes its output. Final provisioning identities and phone-number types must be supplied explicitly on **Migrations**.

### Safety flags and configuration actions

The locked flags are enforced on every save:

| Setting | Required value |
|---|---|
| `Assessment.ReadOnly` | `true` |
| `Migration.AllowExecution` | `false` |
| `Porting.ReleaseFromACSBeforeMove` | `false` |

| Action | Behavior |
|---|---|
| **Save** | Persist edits to the local assessment config, retain a masked stored ACS key and enforce the safety flags |
| **Run assessment** | Start **Plan** mode using the **saved** configuration |
| **Run licensing only** | Start **Licensing** mode using the **saved** configuration |
| **Configurations** back link | Return to the list; unsaved form edits are not saved |

**Save before running.** The run buttons do not save pending edits. Settings from the sample that are not exposed in the form are retained; there is no assessment-config JSON editor in this UI.

## Assessments: steps and results

### Start a run

1. Optionally select **Generate demo run** on **Assessments**. It creates fictional evidence locally without sign-in; it is not customer readiness evidence.
2. For a real run, save a configuration, then select **New assessment** on **Assessments**.
3. In the **Start assessment** dialog, select **Mode** and **Configuration**. Incomplete configs are unavailable for the selected mode.
4. Select **Start** and complete any sign-in prompts shown in the browser or **Log** tab. **Cancel** closes the dialog without starting a run.
5. Wait for the run to finish, then inspect the status, collection errors and readiness results.

| Mode | Output |
|---|---|
| **Plan** | ACS/Teams and applicable D365 assessment, configured licensing checks, readiness report and proposed migration plan |
| **Assess** | Assessment, configured licensing checks and readiness report; no migration plan |
| **Licensing only** | License inventory/readiness; no ACS details needed, no ACS/D365 assessment or migration plan |

The **Run assessment** configuration-page button starts Plan directly; use **New assessment** to choose Assess instead.

### Status and overview

The assessment list shows run ID, process status, start time, scenario, saved config name, assessed number count, readiness verdict and assessment blocker count. A **Demo** badge identifies synthetic data.

| Status | Meaning |
|---|---|
| `Running` | Collection is still in progress; evidence is not final |
| `Succeeded` | The runner finished; still inspect readiness, failed datasets and blockers |
| `Failed` | The run failed; inspect the reported error and log |
| `Interrupted` | The worker stopped unexpectedly or a reserved run never started |
| `Incomplete` | Older CLI evidence lacks the files required to consider the run complete |

On a run page:

- **Refresh** reloads the results. **Assessments** returns to the list.
- Read-only markers must show `ReadOnly = true` and, when there is a plan, `ExecutionAllowed = false`.
- **Summary tiles** count Numbers, ACS Direct Offer, ACS Direct Routing, Unknown source, Assessment blockers, Plan rows ready, RA licenses free and Phone System seats free.
- **Readiness** shows the overall verdict and per-area status/detail. `Action required`, `Manual validation required`, and `Not assessed` are not equivalent to Ready.
- **Global gates** summarize Teams collection, D365 collection or NotApplicable, required SBC-domain verification, Resource Account SKU availability and licensing readiness.
- **Before approval** warns about incomplete collection, missing evidence or failed datasets. Resolve these and every blocker before seeking approval.
- **Prepare migration** appears for a successful, non-demo assessment. It opens Migrations and prepares an editable draft from that run's saved evidence and configuration snapshot. Confirm replacement if a draft already exists. Importing does not approve any change.

### Result tabs and controls

Tabs appear only when their evidence is available.

| Tab | Fields and actions |
|---|---|
| **Readiness report** | Consolidated report by area, verdicts and findings. **Download .md** / **Download .json** export the report |
| **Migration plan** | **All**, **Blocked**, **Ready** filters and search by number, UPN or blocker. Columns: Wave, Number, Source/target, Target Resource Account, Cutover strategy, D365 status, RA license status, Ready and Blockers. Approval remains Pending in generated evidence |
| **Number reconciliation** | Number, classified Source, proposed Target, In ACS inventory, ACS route matches, D365 status and Blocking issue. Investigate unknown sources and mismatches |
| **Domains & SBC** | SBC FQDN, Required domain, Domain status and Teams gateway/FQDN status. Verify expected existing gateways and resolve domain issues |
| **Data collection** | Teams and D365 tables: Dataset, Status, Records and Error. Missing or failed collection is not success |
| **Customer actions** | Domain/DNS-owner steps and **Download .md** |
| **Licensing** | Licensing verdict; SKU, user and Resource Account scan states; Phone System/Resource Account seats free and purchased; incremental demand and seats to acquire. Findings show Area, Status, Detail. SKU inventory shows SKU, Phone System/Teams/Resource Account flags, Enabled, Consumed, Free and Status |
| **Direct Offer prep** | Number, Target PSTN model, Destination tenant and Release before move. Preparation worksheet only: not a submitted number-move request |
| **Log** | Worker output, sign-in/device-code instructions and errors; updates while the run is active |
| **Files** | Evidence filename, size and **Download** |

Reassess after correcting blockers. Keep the original run evidence; do not edit output files to manufacture readiness or approval.

## Migrations: steps and actions

### Prepare and preview

#### Reuse collected assessment data

On **Migrations**, select a **Source assessment** and choose **Load from assessment**, or select **Prepare migration** on a completed assessment. Only successful, non-demo assessment runs are offered; licensing-only runs are excluded. Both Assess and Plan runs are supported.

The draft uses the **saved assessment snapshot**, never a newer edited configuration. It imports tenant and ACS details, configured TPE application/delivery settings, planned or reconciled numbers and target number types, proposed Resource Account UPNs, matching collected account identities, and applicable D365 phone-record IDs/environment. A missing snapshot leaves settings blank with a warning. Failed/missing Resource Account inventory never implies an account does not exist: select its operation manually.

Review the source link/date, assessment blockers and **missing values at import** checklist. Approval, application display name/type, endpoint type, and unavailable values remain blank; policies, emergency locations and queue/workstream bindings are not guessed. Phone/license/access and D365 modes default to validation-only; Event Grid defaults to ValidateExisting. Review the intended operations and assignment modes explicitly before approval. Imported evidence is historical and does not establish live readiness. Run **Validate input** after completing edits, then follow the preview/approval steps below.

Loading another source, template or JSON requires replacement of the draft; a failed assessment import preserves it. Basic and JSON share the imported draft. The source remains in Application Notes when the input is saved; the displayed import checklist is not a live validator. Drafts remain in page memory until reload.

**Configurations** remains the editor for saved assessment **inputs**, not a discovered-inventory editor. Loading assessment data into a migration draft does not overwrite the configuration or assessment evidence.

1. Obtain plan, number-readiness, change and rollback approvals through the customer's process.
2. Open **Migrations**. Choose the **Scenario template** and select **Load template**, confirming replacement of the current draft; or use **Import provisioning JSON** to replace the draft from a local file.
3. Replace all fictional sample values. **Basic** is the default form view. **JSON** exposes the complete authoritative input. Both views edit one draft; switching views alone preserves its exact text. Editing Basic serializes the updated object while retaining unexposed settings.
4. Use **Add Resource Account** for each required account/number. It copies the current application and ACS IDs but leaves the new identity and phone number blank; number and license assignment default to `ValidateOnly`. **Remove Resource Account** removes that draft entry after confirmation, not a tenant account.
5. Select **Validate input**. This checks JSON Schema and shared consistency rules and displays the input SHA-256. It does not sign in, verify live number ownership or grant approval.
6. Select **Run preview**, complete sign-in and review the live checks, proposed actions, log and audit. **Run WhatIf** is an additional simulation, but is not a substitute for the successful Preview required by the UI execution gate.
7. Download the exact saved input and obtain approval for its displayed SHA-256. An edited draft requires a new preview and review.

Drafts exist only in page memory until reload; the migration page has no **Save** button. Starting a run persists its input snapshot. Importing JSON or loading a template replaces the current draft. Invalid JSON or an incompatible structure stays in JSON view with an error; it is not silently discarded.

**Dates:** `Expires at (UTC)` / `changeApproval.expiresAtUtc` is optional metadata. A past date does **not** block Preview, WhatIf or Execute. Approval status must still be `Approved`; operators must confirm actual authorization and the change window.

### Execute an approved preview

1. Confirm the authorized change window and rollback plan. Use the normal running web UI; no restart is needed to execute a preview.
2. On Migrations, open the approved successful **Preview** run. Check the tenant, input SHA-256, downloaded input, audit, live number readiness and rollback plan.
3. Select **Execute approved preview**.
4. In the confirmation dialog, acknowledge the exact-input/hash, readiness, approval, active-window and rollback checks.
5. Type `EXECUTE <exact-tenant-id>` exactly, then select **Execute tenant changes**. **Cancel** closes the dialog without starting execution.
6. Review the new execution run and complete the remaining validation gates below.

Execution copies the saved Preview input, not the current editor draft. The server verifies preview status, audit mode, matching hashes, input validity, approval status and the typed tenant confirmation. Browser confirmation replaces per-action terminal confirmations.

**Execute approved preview** is unavailable when the run is not a successful Preview with audit evidence or that preview has already been used for execution. A successful WhatIf is not eligible. One preview can be used only once, including when execution fails or is interrupted. There is no automatic retry: inspect live state, decide on rollback and create a fresh preview before another attempt.

## Migration Basic fields

Paths below are in the separate provisioning input. `resourceAccounts[]` means the current Resource Account entry. Use real customer values and retain the complete template structure.

### Customer and tenant; change approval

| Field | JSON path | Meaning |
|---|---|---|
| Tenant ID | `tenantId` | Destination/customer tenant GUID |
| Scenario | `workloadMode` | ACS to Teams only = `ACS-Teams-Only`; ACS + D365 Contact Center to Teams = `ACS-D365-Teams` |
| Plan ID | `changeApproval.planId` | Approved plan identifier |
| Change reference | `changeApproval.changeReference` | Customer change/ticket reference |
| Approval status | `changeApproval.status` | Must be `Approved`; selecting it records the customer's approval, it does not obtain one |
| Approved by | `changeApproval.approvedBy` | Responsible approver |
| Approved at (UTC) | `changeApproval.approvedAtUtc` | Approval timestamp, for example `2026-12-08T10:00:00Z` |
| Expires at (UTC) | `changeApproval.expiresAtUtc` | Optional timestamp or `null`; not an enforced run deadline |

### Application

| Field | JSON path | Meaning |
|---|---|---|
| Application (client) ID | `application.applicationId` | Actual customer Call Automation/CCaaS application ID, not a generic sample or an assumed Microsoft application |
| Display name | `application.displayName` | Application description in the input; does not create or rename an app registration |
| Application type | `application.applicationType` | `CallAutomation`, `D365ContactCenter` or `ThirdPartyCCaaS` |
| Owner | `application.owner` | Optional application owner |
| Notes | `application.notes` | Optional operational context |

### Azure Communication Services

| Field | JSON path | Meaning |
|---|---|---|
| Endpoint | `acs.endpoint` | Customer ACS HTTPS endpoint; no access key belongs in this input |
| Immutable resource ID | `acs.immutableResourceId` | ACS ID used to associate Resource Accounts |
| Azure resource ID (ARM) | `acs.azureResourceId` | ACS ARM path used as the Event Grid source; needed for Event Grid checks/creation |
| Subscription ID | `acs.subscriptionId` | Azure subscription selected at migration sign-in when supplied |
| Teams Extension access assignment | `acs.teamsExtensionAccessAssignment.mode` | `ValidateOnly` or `CreateIfMissing`; records intended access-assignment handling, **not implemented** by this provisioning script |
| Teams Extension API version | `acs.teamsExtensionAccessAssignment.apiVersion` | Schema requires `2025-06-30`; does not itself call that API |

Complete/verify the actual Teams Extension access assignment separately.

### Resource Accounts

| Field | Path within `resourceAccounts[]` | Meaning |
|---|---|---|
| User principal name | `userPrincipalName` | Account identity, for example `cc-ra-support@contoso.com`; used for lookup |
| Display name | `displayName` | Name used when creating the account; the script does not rename existing accounts |
| Operation | `operation` | `Create`, `Update` or `Reuse`; see the distinction below |
| Object ID | `objectId` | Existing account's Entra/Teams object GUID; required for Reuse, optional for Update, and checked against the live account when supplied |
| Application (client) ID | `applicationId` | Must match `application.applicationId`; associated and synchronized during execution |
| Immutable resource ID | `acsImmutableResourceId` | Must match `acs.immutableResourceId`; used for the ACS association |
| Phone number | `phoneAssignment.phoneNumber` | Required E.164 number, such as `+12065550100`; must be ready for the intended Teams assignment |
| Phone number type | `phoneAssignment.phoneNumberType` | `DirectRouting`, `CallingPlan` or `OperatorConnect`; does not move/port a number into Teams |
| Phone number assignment | `phoneAssignment.assignmentMode` | `Assign` requests Teams number assignment during Execute; `ValidateOnly` skips that write, not all other Resource Account writes |
| Voice routing policy | `phoneAssignment.voiceRoutingPolicy` | Optional policy to grant; a populated value requests that grant during Execute |
| Emergency location ID | `phoneAssignment.emergencyLocationId` | Optional location GUID passed with number assignment |
| Resource Account SKU | `license.resourceAccountSku` | Schema requires `PHONESYSTEM_VIRTUALUSER` |
| License assignment | `license.assignmentMode` | `ValidateOnly` or `AssignIfMissing`; intent only, not a runtime license validation or assignment implementation |
| Outbound Calling Plan SKU | `license.outboundCallingPlanSku` | Optional outbound licensing requirement; not purchased or assigned by this script |

| Operation | Live account requirement | Actual distinction |
|---|---|---|
| `Create` | Must not already exist | Creates a Resource Account, then performs configured provisioning |
| `Update` | Must exist at the supplied UPN | Object ID is optional; if supplied it must match |
| `Reuse` | Must exist at the supplied UPN | Object ID is mandatory and must match, adding an identity guard |

**Reuse is not read-only.** Update and Reuse otherwise follow the same association, synchronization, number-assignment and routing-policy logic. Changing the top-level application/ACS IDs does not rewrite existing account entries automatically; keep them consistent.

### Resource Account Dynamics 365 binding

These fields describe the D365 association, not the Teams phone-number assignment. They are **not live-validated or applied by the provisioning script**; use a separately approved D365 workflow.

| Field | Path within `resourceAccounts[]` | Meaning |
|---|---|---|
| D365 Contact Center is in scope | Presence of `d365Binding` | Enables binding fields for this account; turning it off sets the binding to `null` |
| Environment URL | `d365Binding.environmentUrl` | Customer Dataverse environment |
| Phone number record ID | `d365Binding.phoneNumberRecordId` | D365 phone-number record GUID |
| Workstream ID | `d365Binding.workstreamId` | Optional D365 workstream GUID |
| Queue ID | `d365Binding.queueId` | Optional D365 queue GUID |
| Binding mode | `d365Binding.bindingMode` | `ValidateOnly`: intent to check the existing association; `UpdateAfterTeamsValidation`: intent to update it only after Teams validation |

In `ACS-Teams-Only`, every `d365Binding` must be `null` or omitted. Changing Scenario does not clear existing bindings; turn them off explicitly. Enabling a previously disabled binding creates blank required fields: fill them before validation.

### Event Grid

| Field | JSON path | Meaning |
|---|---|---|
| Delivery mode | `eventGrid.deliveryMode` | `EventGrid`: inspect/request a subscription; `DirectWebhook`: Event Grid provisioning is not applicable, and direct application delivery still needs separate validation |
| Subscription mode | `eventGrid.subscriptionMode` | `ValidateExisting`, `CreateIfMissing` or `UpdateExisting`; see behavior below |
| Subscription name | `eventGrid.subscriptionName` | Required nonempty name for EventGrid delivery |
| Endpoint | `eventGrid.endpoint.url` | Destination HTTPS endpoint; do not include secret-bearing URLs in shared input/evidence |
| Endpoint type | `eventGrid.endpoint.endpointType` | `WebHook`, `AzureFunction`, `EventHub`, `ServiceBusQueue` or `ServiceBusTopic`; creation path accepts only WebHook/AzureFunction |
| Maximum delivery attempts | `eventGrid.retryPolicy.maxDeliveryAttempts` | Integer 1-30; passed when creating a missing subscription |
| Event time to live (minutes) | `eventGrid.retryPolicy.eventTimeToLiveMinutes` | Integer 1-1440; passed when creating a missing subscription |

Subscription behavior:

- **ValidateExisting** reads the named subscription and checks IncomingCall event inclusion and the endpoint URL when available. It makes no changes. Inspect the reported status: a missing/mismatched subscription does not necessarily fail the entire run.
- **CreateIfMissing** requests creation only when the status is Missing during a confirmed Execute run. It does not repair an existing mismatched subscription or update a healthy one.
- **UpdateExisting** does not implement updates. If the subscription is not Valid, the script throws and requires a separate approved workflow. This check occurs after Resource Account actions, so an Execute failure can follow earlier changes.

Event Grid status `Valid` is a limited configuration check, not an endpoint handshake or proof of incoming-call delivery.

## Migration JSON-only fields

**JSON** exposes every Basic field plus the following settings. Refer to the [schema](../schema/tpe-provisioning-input.schema.json) and supplied [ACS-only](../templates/tpe-provisioning-input.acs-teams-only.sample.json) / [ACS + D365](../templates/tpe-provisioning-input.sample.json) templates. Unknown schema properties are rejected.

| JSON path | Meaning and current implementation |
|---|---|
| `schemaVersion` | Required value `1.0` |
| `eventGrid.eventTypes` | Nonempty, unique string list including `Microsoft.Communication.IncomingCall`; passed during subscription creation |
| `eventGrid.endpoint.deadLetterStorageResourceId` | Optional dead-letter destination metadata; not applied by the current creation helper |
| `eventGrid.filters.subjectBeginsWith` | Optional filter metadata; not applied by the current creation helper |
| `eventGrid.filters.subjectEndsWith` | Optional filter metadata; not applied by the current creation helper |
| `eventGrid.filters.advancedFilters` | Array of filter objects, preserved in input; not applied by the current creation helper |
| `eventGrid.validation.requireEndpointHandshake` | Schema requires `true`; records a required separate gate, does not execute a handshake |
| `eventGrid.validation.requireIncomingCallTest` | Schema requires `true`; records a required separate gate, does not place or verify a call |
| `eventGrid.validation.expectedHttpSuccessCodes` | Array of HTTP 2xx integers; sample uses `[200, 202]`; records expected results for separate endpoint validation |

Do not treat schema acceptance or preserved advanced settings as proof that the corresponding Azure/application configuration has been deployed.

## Migration results and remaining work

The migration list shows **Run**, **Mode**, **Status**, **Started** and **Input SHA-256**. Open a row to see:

| Field or action | Meaning |
|---|---|
| Status and Mode | Runner outcome and Preview/WhatIf/Execute distinction |
| Tenant | Tenant from the saved authoritative input |
| Input SHA-256 | Hash of the exact saved input, not a readiness score |
| **Download exact input** | Download the snapshot reviewed for that run |
| **Refresh** | Reload status and results |
| **Back to migrations** | Return to preparation and history |
| Provisioning audit: Mode | Actual recorded provisioning mode |
| Any changes executed | True when at least one action ran; not a claim that every requested step succeeded |
| Event Grid | Reported subscription check status; a separate delivery test is still required |
| Audit table | Target, Action, Outcome and Detail for recorded actions |
| Run log | Sign-in instructions, progress, warnings and failures |
| Evidence files | Filename, size and **Download** for each available file |

Action outcomes include `Preview`, `WhatIf`, `Done`, `Skipped` and `Declined`. `Done` means that action ran and its captured state was verified during real execution, not that its end-to-end service behavior was validated. Evidence from a failed run may be partial; the audit/CSV are written at the end of the provisioning script and may be absent on early failure. The separate change journal is saved **before each tenant write**, then updated with success/failure and observed state when available.

Complete these separate gates before closing the change:

1. Verify actual Teams Resource Account, app/ACS association, number and policy state.
2. Acquire/assign and verify Resource Account and any required outbound licenses.
3. Complete and verify ACS Teams Extension access assignment.
4. Arrange/confirm number porting or support-assisted moves separately. Never release ACS numbers prematurely.
5. Verify Event Grid ownership, configured filters/retry/dead-letter requirements, endpoint handshake and actual IncomingCall delivery.
6. Test application handling and applicable inbound, outbound, IVR, queue, transfer, recording and emergency scenarios.
7. For D365, perform the approved binding validation/update after Teams and call validation.
8. Retain evidence, confirm acceptance and follow the [runbook](../Runbook.md) for rollback/closure.

## Rollback: steps and actions

Rollback compensates for recorded changes; it is not a tenant-wide backup, transaction or blind replay of commands. It does not start automatically.

1. Stop competing changes. Open the original migration **Execute** run, including a failed or interrupted run.
2. Select **Preview rollback**. This signs into Teams using the recorded tenant and reads current state without changing the tenant. Older runs without a change journal display a manual-recovery explanation.
3. Open the completed **RollbackPreview** run. Check the original execution, tenant, change-journal SHA-256 and rollback-preview SHA-256.
4. Review every row. Expand **Before / current / expected** to compare original state, live state and the expected migration result. Download the preview for peer approval.
5. Select **Execute reviewed rollback**, acknowledge the reviewed scope/approval/manual work, type `ROLLBACK <exact-tenant-id>` and select **Restore eligible changes**. **Cancel** starts nothing.
6. Review the **RollbackExecute** results and logs. `NeedsAttention` means recovery is incomplete, not success. Complete manual work and validate service behavior and real calls.
7. After failure/interruption, use **Preview rollback again**. Each preview is single-use, even if execution fails. A new preview reconciles the cumulative rollback journal and skips verified restorations; never delete journals to force a retry.

| Field or action | Meaning |
|---|---|
| **Preview rollback** | Read-only reconciliation of an Execute run with its before-state journal |
| **Back to original execution** / Original execution link | Open the source run and download its change and cumulative rollback journals |
| **Refresh** | Reload this rollback run's status, evidence and results |
| **Preview rollback again** | Start a fresh read-only preview against the same original execution; use this to resume |
| Change journal SHA-256 | Hash binding this attempt to the original before-state evidence |
| Rollback preview SHA-256 | Hash of the exact reviewed preview, copied unchanged into the execution attempt |
| **Execute reviewed rollback** | Available only for an unused successful rollback preview with at least one Ready restoration |
| Confirmation acknowledgment | Confirms review of the original execution, states, eligible steps, manual work and rollback approval |
| Tenant confirmation | Exact `ROLLBACK <tenant-id>` phrase, independent of migration execution confirmation |
| Restoration preview | Target, operation, eligibility, reason and expandable original/current/expected state |
| Restoration results | Target, operation, outcome and detail for this attempt |
| Evidence files / **Download** | This attempt's preview or result; cumulative recovery evidence stays with the original execution |

| Eligibility/outcome | Meaning |
|---|---|
| `Ready` | Live state matches the recorded migration result, or a recognized checkpoint from an interrupted rollback |
| `AlreadyRestored` | Live state matches the original values; no write is needed |
| `Covered` | Derived synchronization is not reversed independently; association restoration repeats synchronization |
| `Manual` | No verified automatic inverse for this operation/state |
| `Conflict` | Unexpected live drift or changed approval evidence; no overwrite |
| `Unavailable` | Required live state could not be read; resolve the displayed error |
| `Blocked` | A later dependent operation on the same account needs attention |
| `Restored` | Original captured state was restored and re-read successfully |
| `Failed` | Restoration failed or could not be verified; preserve evidence and preview again |

### Supported and manual recovery

- **Existing-account app/ACS association:** restores recorded non-empty IDs, then synchronizes. Clearing an originally empty app/ACS ID is manual because a supported clearing inverse has not been verified.
- **Voice routing policy:** restores the prior direct assignment, or removes the new direct assignment with `$null` so inheritance applies again. Inherited-policy drift is checked, not overwritten.
- **Phone assignments:** restores eligible simple primary assignments, prior emergency locations and `EnterpriseVoiceEnabled`, or removes a newly assigned number. Each inverse write is journaled. Multiple/alternate assignments and numbers originally owned by another target remain manual. A previous number reassigned to somebody else causes a conflict, not a forced reassignment.
- **New Resource Accounts:** retained, along with their associated changes, for separately approved manual cleanup. No account is deleted.
- **Event Grid creation:** recorded, but deletion/cleanup is manual. Verify subscription ownership, filters and later edits.
- **Other gates:** carrier/ACS number moves or ports, D365 bindings, licenses, ACS access assignments, SBC/routing outside the recorded scope and application handling remain separate approved recovery tasks.

Before-state reads must succeed before that operation writes; an unavailable required field stops the write. A timeout does not imply nothing changed: Started/Failed entries are reconciled against live state. Unexpected partial states require manual investigation. No rollback operation overwrites an unrecognized state. Teams does not support an atomic compare-and-swap, so eliminate competing administrators/automation during recovery.

Forward execution also uses immutable account IDs and refuses a number write if it would transfer a number from another Teams target or replace an account's multiple/alternate assignments. Those changes require a separate approved workflow; earlier steps may already be journaled and applied.

Use the full execution folder as the recovery unit. `Teams-TPE-Change-Journal.json` is immutable evidence; `Teams-TPE-Rollback-Journal.json` accumulates inverse steps across attempts. Each attempt has its own output folder. CLI execution refuses to replace an existing journal; put a new approved input in a new folder for another forward run. Journals contain customer account/number state: protect them like other evidence. Recovery is offline-tested, not certified against a live tenant; rehearse in a non-production tenant with your module versions before production.

## Storage, security and troubleshooting

Paths below are relative to the toolkit root:

| Path | Contents |
|---|---|
| `config/<name>.json` | Saved assessment configuration, including the ACS key; configs other than samples are git-ignored |
| `output/<timestamp>/` | Assessment evidence |
| `output/demo-<timestamp>/` | Synthetic demo evidence |
| `output/<run>/config-used.json` | Assessment configuration snapshot with ACS key masked |
| `output/<run>/run.log`, `run.err.log` | Worker output and errors |
| `output/<run>/run-status.json` | Persistent runner status; not offered in the Files download list |
| `output/migration-<timestamp>/tpe-provisioning-input.json` | Exact migration input, preserved with its hash |
| `output/migration-<timestamp>/Teams-TPE-Provisioning-Result.csv` | Per-account provisioning results, actions and mode |
| `output/migration-<timestamp>/Teams-TPE-Provisioning-Audit.json` | Input hash, plan/change references, action outcomes and Event Grid status |
| `output/migration-<timestamp>/Teams-TPE-Change-Journal.json` | Durable original before/desired/observed state and Started/Done/Failed write records |
| `output/migration-<timestamp>/Teams-TPE-Rollback-Journal.json` | Cumulative compensating writes and verification across rollback attempts |
| `output/rollback-<timestamp>/Rollback-Preview.json` | Read-only per-step eligibility and original/current/expected states |
| `output/rollback-<timestamp>/rollback-preview-approved.json` | Exact approved rollback preview copied into an execution attempt |
| `output/rollback-<timestamp>/Rollback-Result.json` | This attempt's outcomes and Succeeded/NeedsAttention status |

UI run folders can have numeric suffixes if names collide. CLI assessment runs can also appear in history; their terminal output is not retroactively available as a UI log.

The UI listens on loopback only, validates Host headers and requires the session token for API calls. It loads no external scripts/fonts. These controls do not replace workstation access controls: protect configs, provisioning inputs, logs and downloads as customer data. The config API masks stored ACS keys; do not add credentials to migration input or endpoint URLs.

| Symptom | Action |
|---|---|
| Port already in use | Stop the intended old server or choose another port; do not terminate unrelated processes |
| Session link required / invalid token | Use the latest terminal `Open:` link; each restart changes the token |
| Missing module badge or module error | Install the required module through your approved process, then retry |
| Configuration has problems / run button disabled | Save the config and resolve the displayed mode-specific checks; licensing-only does not require ACS details |
| Changed config not reflected in a run | Save before using a run button; it reads the file on disk |
| Run remains Running | Check Log for authentication prompts; use Refresh. Interrupted/failed execution may have made partial changes |
| Cannot open Basic view | Correct the JSON syntax/structure in JSON; your draft is retained |
| Draft disappears after reload | Drafts are not autosaved; preserve a run's input snapshot before reloading |
| Application ID / ACS ID mismatch | Match every Resource Account's values to the top-level Application/ACS fields |
| Reuse requires Object ID | Supply the existing account's verified object GUID; Reuse is not a no-write operation |
| Execute button disabled | Open an unused successful Preview with audit evidence; WhatIf is not sufficient |
| Hash mismatch / preview already used | Do not edit saved evidence. Inspect live state and create/reapprove a fresh preview |
| Expired approval message from an older server | Update/restart the server and reopen its new link. Current code does not block runs on a past expiry date |
| Succeeded but Event Grid is Missing or a gate is incomplete | Review individual statuses; script completion does not certify migration readiness or completion |
| Execute failed or was interrupted | Stop, inspect live state and logs, assess rollback and obtain authorization before a new preview/retry |
| Rollback unavailable / no change journal | Older runs require manual recovery; before-state cannot be reconstructed safely |
| Rollback `Conflict`, `Unavailable` or `Blocked` | Resolve displayed drift/read errors and dependent work; do not edit evidence or force overwrite; create a fresh preview |
| Rollback `Manual` or `NeedsAttention` | Automatic recovery is incomplete; complete the documented manual steps and validate service behavior |

For operational stop conditions, sign-off and rollback, follow [Runbook.md](../Runbook.md).
