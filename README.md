# ACS to Teams Phone Extensibility migration toolkit

**Customer README | Toolkit v9-aligned**

Start here to assess ACS telephony, review migration readiness and optionally provision approved Teams Phone Extensibility (TPE) configuration. For execution checklists, validation, troubleshooting and rollback, see [Runbook.md](Runbook.md).

> **Safety:** Assessment is read-only. Provisioning can change Teams and Event Grid. A `Ready` assessment does not authorize a change.

## Toolkit layout

| Path | Purpose |
|---|---|
| `Invoke-MigrationAssessment.ps1` | Read-only assessment and migration-plan generation (`-Mode Assess` or `Plan`) |
| `Test-TpeProvisioningInput.ps1` | Validates a provisioning input file against the schema |
| `Invoke-TeamsTpeProvisioning.ps1` | Previews or applies approved Teams Phone Extensibility provisioning |
| `src/` | PowerShell modules used by the assessment: `MigrationToolkit`, `D365Topology`, `TeamsReadiness`, `MigrationPlan` |
| `config/` | Assessment config samples; also holds your `config.json` and `tpe-provisioning-input.json` |
| `templates/` | Provisioning input samples plus plan, porting, approval and customer-action templates |
| `schema/` | JSON Schema for the provisioning input; see [schema/README.md](schema/README.md) and [schema/AUTHORITY.md](schema/AUTHORITY.md) |
| `output/` | Timestamped assessment evidence (`output/<timestamp>/`) |
| `src/AssessmentRunner.psm1` | Orchestrates the full read-only assessment; shared by the CLI and the web UI |
| `web/` | Optional local web UI (`Start-WebUI.ps1`) for configs, assessments and the results dashboard |
| `tools/New-DemoAssessment.ps1` | Generates a demo run from synthetic data, with no tenant or network access |
| `tests/` | Offline Pester tests (`Invoke-Pester ./tests`) and the ACS-to-Teams-only reconciliation test |

## 1. Choose a scenario

| Scenario | Assessment template | Provisioning template |
|---|---|---|
| ACS + Dynamics 365 Contact Center → Teams | `config/config.sample.json` | `templates/tpe-provisioning-input.sample.json` |
| ACS → Teams only | `config/config.acs-teams-only.sample.json` | `templates/tpe-provisioning-input.acs-teams-only.sample.json` |

For ACS-only, use `D365.Enabled = false` in assessment and `workloadMode: "ACS-Teams-Only"` with `d365Binding: null` or omitted in provisioning. D365 checks and binding are not applicable.

Assessment covers ACS Direct Routing, Direct Offer and mixed deployments. Default targets are Teams Direct Routing and Teams Calling Plan respectively. These are planning defaults, not confirmation of country, carrier or number eligibility. Operator Connect may be used as a separately prepared Teams number type.

## 2. Understand the safety boundary

| File | Role | Rule |
|---|---|---|
| `config/config.json` | Assessment and planning only | Keep `Assessment.ReadOnly = true`, `Migration.AllowExecution = false`, `Porting.ReleaseFromACSBeforeMove = false`. Protect ACS credentials. |
| `config/tpe-provisioning-input.json` | **Only authoritative persisted input for approved provisioning** | Must contain exact approved tenant, application, ACS, Resource Account, number, Event Grid and change-approval data. Record and approve its SHA-256 hash. |

The provisioning script does **not** read values from the assessment config, migration-plan JSON, CSV exports or environment variables. Do **not** follow older instructions to enable `Migration.AllowExecution` or supply `-ApprovalId`. Runtime controls are `-InputPath`, optional `-SchemaPath`, `-Execute`, `-Confirm` and `-WhatIf`.

**Assessment creates:** ACS inventory and source classification, optional D365 topology, domain and Teams readiness, reconciliation, a proposed migration plan and Direct Offer move-preparation worksheet.

**Approved provisioning can:** Create/reuse/update Teams Resource Accounts, associate the intended application and ACS immutable ID, synchronize accounts, assign approved Teams numbers, apply a specified voice routing policy, validate Event Grid or create a missing IncomingCall subscription when explicitly approved.

**Not automated:** Teams Phone Resource Account license assignment, ACS Teams Extension access assignment, ACS-to-Teams number migration or ACS release, D365 binding, updating an existing Event Grid subscription, endpoint handshake or real call validation. Each is a separate customer-owned gate.

## 3. Prepare

Run from the extracted toolkit root using PowerShell **7.2+**, an approved workstation, correct customer-tenant access and protected evidence storage. Install modules through your approved process:

```powershell
$PSVersionTable.PSVersion
Install-Module Microsoft.Graph -Scope CurrentUser
Install-Module MicrosoftTeams -Scope CurrentUser
Install-Module Az.Accounts -Scope CurrentUser
Install-Module Az.EventGrid -Scope CurrentUser # When Event Grid is used
Get-Module Microsoft.Graph, MicrosoftTeams, Az.Accounts, Az.EventGrid -ListAvailable |
  Select-Object Name, Version
```

### Optional: local web UI

Instead of editing JSON and reading CSVs by hand, you can run steps 4 and the review in a local browser UI. It uses the same scripts and writes the same `output/<run>/` evidence.

```powershell
Install-Module Pode -Scope CurrentUser
./web/Start-WebUI.ps1            # opens http://127.0.0.1:8743/#token=… in your browser
```

- **Local only:** listens on `127.0.0.1`, checks the `Host` header and requires the per-session token from the printed link. Stop it with Ctrl+C.
- **Configurations:** create from a scenario template and edit in a form. Read-only safety flags are locked on every save. The ACS access key is stored only in `config/<name>.json` and is never sent back to the browser.
- **Assessments:** each run starts a separate `pwsh` process with a live log. Set `Auth.Method` in the config to `Interactive` (browser sign-in), `DeviceCode` (code shown in the run log) or `Certificate` (app-only: `Auth.ClientId`, `Auth.CertificateThumbprint`).
- **Dashboard:** safety markers, global gates, migration plan with Ready/Blocked filters, number reconciliation, domains and SBCs, dataset health, customer domain actions, Direct Offer preparation and file downloads.
- **Generate demo run:** explore the dashboard with synthetic data and no sign-in.
- **Provisioning is not available in the UI.** Use the approved-input process in step 5.

## 4. Run read-only assessment

Copy **one** sample:

```powershell
# ACS + D365
Copy-Item ./config/config.sample.json ./config/config.json
# ACS-only alternative (use instead, not as an additional command):
# Copy-Item ./config/config.acs-teams-only.sample.json ./config/config.json
```

Edit the **complete** `config/config.json` with tenant ID, ACS connection string, ACS resource/subscription, target Resource Account domain and, if enabled, D365 URL. Preserve read-only settings. Never share ACS keys.

```powershell
Connect-AzAccount -Tenant '<customer-tenant-guid>'
Get-AzContext
./Invoke-MigrationAssessment.ps1 -ConfigPath ./config/config.json -Mode Plan
```

Confirm all additional Graph/Teams sign-ins target the same tenant; stop on unexpected write-permission requests.

Review the newest `output/<timestamp>/` folder:

| File | Review |
|---|---|
| `Assessment-Summary.json` | Overall result, blockers and read-only marker |
| `Number-Reconciliation.csv` | Every number's source, target, conflicts and blockers |
| `Domain-And-FQDN-Readiness.csv` | Direct Routing domains, SBC and gateway readiness |
| `Teams-Readiness-Status.csv` | Teams collection health |
| `D365-Topology-Status.csv` | D365 collection health, or NotApplicable in ACS-only mode |
| `Migration-Plan.csv` and `Migration-Plan.json` | Proposed waves and blockers; confirm `ExecutionAllowed = false` |
| `DirectOffer-Porting-Package.csv` | Number-move **preparation only**, not a submitted request |
| `Customer-Domain-Steps.md` | Microsoft 365 domain verification steps to send to the domain/DNS owner |

Resolve failed datasets, unknown numbers, domain/SBC conflicts and assignment blockers before approval. **Stop here if you only need a plan.**

## 5. Optional: approved provisioning

First, obtain plan, number readiness, change-window and rollback approvals. Create the separate input using **one** template:

```powershell
# ACS + D365
Copy-Item ./templates/tpe-provisioning-input.sample.json ./config/tpe-provisioning-input.json
# ACS-only alternative (use instead):
# Copy-Item ./templates/tpe-provisioning-input.acs-teams-only.sample.json ./config/tpe-provisioning-input.json
```

Edit the full JSON. Verify tenant and `changeApproval` (approved, unexpired), the **actual customer Call Automation/CCaaS application ID**, ACS immutable resource ID and separate Azure ARM resource ID, Resource Account identities, E.164 numbers, Teams number types, policies, emergency locations and Event Grid endpoint/ownership. Prefer `ValidateExisting` for a healthy existing IncomingCall subscription; do not create duplicates.

Validate and approve the **exact** input and hash:

```powershell
./Test-TpeProvisioningInput.ps1 -InputPath ./config/tpe-provisioning-input.json
Get-FileHash ./config/tpe-provisioning-input.json -Algorithm SHA256
```

Preview and peer-review:

```powershell
./Invoke-TeamsTpeProvisioning.ps1 -InputPath ./config/tpe-provisioning-input.json
./Invoke-TeamsTpeProvisioning.ps1 -InputPath ./config/tpe-provisioning-input.json -Execute -WhatIf
```

During the approved change window only, compare the hash again with the approved value, then:

```powershell
Get-FileHash ./config/tpe-provisioning-input.json -Algorithm SHA256
./Invoke-TeamsTpeProvisioning.ps1 -InputPath ./config/tpe-provisioning-input.json -Execute -Confirm
```

Outputs are written **next to the input**, normally `config/`:
- `Teams-TPE-Provisioning-Result.csv`
- `Teams-TPE-Provisioning-Audit.json`

**Validation caveat:** The helper validates JSON parsing and JSON Schema when `Test-Json` is available, not live number ownership or all business conditions. Always inspect live state.

**Result recording:** Each tenant-changing step is recorded with its real outcome (`Done`, `WhatIf`, `Preview`, `Declined` or `Skipped`) in the result CSV `Actions` column and the audit JSON `Actions` list. `Executed` is `True` only when at least one step actually ran, and `RunMode` shows `Preview`, `WhatIf` or `Execute`. Evidence files are written in every mode, including `-WhatIf`.

## 6. Validate and close

Separately verify Teams Resource Account and number assignment, license, ACS Teams Extension access assignment, Event Grid IncomingCall delivery, application call handling and applicable PSTN/emergency tests. For D365, complete its binding through a separate approved workflow **after** Teams and application validation. Do not release ACS Direct Offer numbers prematurely. Preserve rollback and sanitized change evidence.

**Next:** Follow [Runbook.md](Runbook.md) for gates, stop conditions, troubleshooting, sign-off and rollback.

**Provenance:** Consolidated from the four supplied v7 customer documents and aligned with the available v9 toolkit source and administrator guide. The scripts were not run against a customer tenant during this documentation review. Verify your delivered package's templates and schema before production use.
