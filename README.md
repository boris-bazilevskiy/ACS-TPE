# ACS to Teams Phone Extensibility migration toolkit

**Customer README | Toolkit v9-aligned**

Start here to assess ACS telephony, review migration readiness and optionally provision approved Teams Phone Extensibility (TPE) configuration. For execution checklists, validation, troubleshooting and rollback, see [Runbook.md](Runbook.md).

> **Safety:** Assessment is read-only. Provisioning can change Teams and Event Grid. A `Ready` assessment does not authorize a change.

## Toolkit layout

| Path | Purpose |
|---|---|
| `Invoke-MigrationAssessment.ps1` | Read-only assessment (`-Mode Assess`), assessment plus migration plan (`-Mode Plan`), or licensing only (`-Mode Licensing`) |
| `Invoke-LicenseReadiness.ps1` | Licensing-only assessment without an ACS config; replaces the standalone `TPE-License-Readiness.ps1` |
| `Test-TpeProvisioningInput.ps1` | Validates a provisioning input file against the schema |
| `Invoke-TeamsTpeProvisioning.ps1` | Previews or applies approved Teams Phone Extensibility provisioning |
| `src/` | PowerShell modules used by the assessment: `MigrationToolkit`, `D365Topology`, `TeamsReadiness`, `LicenseReadiness`, `MigrationPlan`, `AssessmentRunner` |
| `config/` | Assessment config samples; also holds your `config.json` and `tpe-provisioning-input.json` |
| `templates/` | Provisioning input samples plus plan, porting, approval and customer-action templates |
| `schema/` | JSON Schema for the provisioning input; see [schema/README.md](schema/README.md) and [schema/AUTHORITY.md](schema/AUTHORITY.md) |
| `output/` | Timestamped assessment evidence (`output/<timestamp>/`) |
| `src/AssessmentRunner.psm1` | Orchestrates the read-only assessment and writes the consolidated readiness report; shared by the CLI and the web UI |
| `web/` | Optional local web UI (`Start-WebUI.ps1`) for configs, assessments, approved migration provisioning and results; see the [web UI guide](web/README.md) |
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

You can assess, review results and prepare/preview approved provisioning in a browser on this machine. Live provisioning requires a successful preview and explicit tenant confirmation. It runs the same scripts and writes the same evidence. See the [web UI user guide](web/README.md) for setup, all fields and actions, and assessment/configuration/migration workflows.

## 4. Run read-only assessment

Copy **one** sample:

```powershell
# ACS + D365
Copy-Item ./config/config.sample.json ./config/config.json
# ACS-only alternative (use instead, not as an additional command):
# Copy-Item ./config/config.acs-teams-only.sample.json ./config/config.json
```

Edit the **complete** `config/config.json` with tenant ID, ACS connection string, ACS resource/subscription, target Resource Account domain and, if enabled, D365 URL. Optionally set the `Licensing` section (see [License readiness](#license-readiness)). Preserve read-only settings. Never share ACS keys.

```powershell
Connect-AzAccount -Tenant '<customer-tenant-guid>'
Get-AzContext
./Invoke-MigrationAssessment.ps1 -ConfigPath ./config/config.json -Mode Plan
```

Confirm all additional Graph/Teams sign-ins target the same tenant; stop on unexpected write-permission requests.

Review the newest `output/<timestamp>/` folder:

| File | Review |
|---|---|
| `run-status.json` | Run outcome. Confirm `Status = Succeeded`; `Failed` includes the error. |
| `Readiness-Report.md` and `.json` | **Start here.** Consolidated readiness: overall verdict, one status per area (ACS, domains, D365, Teams, licensing, plan) and the blockers to resolve |
| `Assessment-Summary.json` | Overall result, blockers and read-only marker |
| `Number-Reconciliation.csv` | Every number's source, target, conflicts and blockers |
| `Domain-And-FQDN-Readiness.csv` | Direct Routing domains, SBC and gateway readiness |
| `Teams-Readiness-Status.csv` | Teams collection health |
| `D365-Topology-Status.csv` | D365 collection health, or NotApplicable in ACS-only mode |
| `Migration-Plan.csv` and `Migration-Plan.json` | `-Mode Plan` only. Proposed waves and blockers; confirm `ExecutionAllowed = false` |
| `DirectOffer-Porting-Package.csv` | Number-move **preparation only**, not a submitted request |
| `Customer-Domain-Steps.md` | Microsoft 365 domain verification steps to send to the domain/DNS owner |
| `License-Readiness-Summary.json` / `.csv` | License metrics, scan status and licensing verdict |
| `License-Readiness-Findings.csv` | Licensing findings by area |
| `License-SKU-Inventory.csv` | Subscribed SKUs with Phone System, Teams and resource-account flags and seat counts |

Resolve failed datasets, unknown numbers, domain/SBC conflicts, assignment blockers and license gaps before approval. **Stop here if you only need a plan.**

### License readiness

License readiness is a standard, **read-only** part of the assessment. It runs automatically after the Teams readiness step whenever the Teams assessment is enabled (`Teams.Enabled`, on by default). It reuses the same sign-in and configuration: `Directory.Read.All` already covers subscribed SKUs and user license assignments, and the SKUs and Teams resource accounts collected for Teams readiness are reused. It never purchases, assigns or removes licenses.

It checks:

- Phone System (`MCOEV`) and resource-account (`PHONESYSTEM_VIRTUALUSER`, `MCOEV_VIRTUALUSER`) seat capacity across enabled SKUs.
- Accounts with Phone System but no recognized Teams plan (`TEAMS1`, `TEAMS_GOV`, `TEAMS1_GOV`, `TEAMS1_FACULTY`, `TEAMS1_STUDENT`).
- Existing Teams resource accounts without a resource-account license, or with sign-in enabled.
- Whether free seats cover the new Phone System users and new resource accounts the migration needs.

User licenses are read in memory only; no user list is exported.

**Connected to the migration plan.** Every planned Resource Account (`TargetResourceAccountUPN`) that doesn't exist in Teams yet needs a resource-account seat. Unless you set `Licensing.AdditionalResourceAccounts`, that count is the licensing demand. In Plan mode each plan row gets a `ResourceAccountLicense` value:

| Value | Meaning |
|---|---|
| `Seat available` | New Resource Account; a free seat is available. Free seats go to rows in plan order, Pilot first. |
| `Seat needed` | New Resource Account and no free seat left. The row is blocked: *No free Teams Phone Resource Account license*. |
| `Licensed` | The Resource Account exists and has a resource-account license. |
| `Missing` | The Resource Account exists without a resource-account license. The row is blocked. |
| `Not verified` | SKUs, users or Teams resource accounts could not be read, or the existing account couldn't be matched to Entra. The row is blocked until the license is verified. |

`Migration-Plan.json` → `GlobalGates` also records `LicenseReadiness` (the licensing verdict) and `ResourceSeatsNeeded`.

**Configuration** (`Licensing` section, all optional):

| Setting | Default | Meaning |
|---|---|---|
| `Enabled` | `true` | Run license checks with assessments. They also stop when `Teams.Enabled` is `false`. |
| `AdditionalPhoneUsers` | `0` | Users who will **newly** need Phone System licenses. Not the total. |
| `AdditionalResourceAccounts` | `null` | New resource accounts. `null` = count from the migration plan. |
| `ScanUsers` | `true` | Read user license assignments (needed for entitlement and resource-account checks). |
| `ScanResourceAccounts` | `true` | Check existing Teams resource accounts. |

**Incomplete evidence is never read as "none".** If subscribed SKUs can't be read, seat counts and shortages are left unknown, and user and resource-account licenses aren't judged. If existing Teams resource accounts weren't checked, new accounts aren't counted from the plan; set `AdditionalResourceAccounts` instead. Both cases report *Manual validation required*.

**Verdicts:** *Ready* means a specific check passed; it doesn't certify migration readiness. *Additional licenses required* means the demand exceeds free seats or an existing resource account is unlicensed. *Manual validation required* means evidence is incomplete or a scan was skipped. The licensing verdict is the most severe finding. In the consolidated report, *Additional licenses required* counts as *Action required*.

**Limitations:** figures are an indicative, tenant-wide capacity comparison, not a purchase recommendation. Spare seats may not suit every user (prerequisites, SKU restrictions). Existing users' license reuse can't be assessed without a target-user roster. The recognized plan names may not cover every government or legacy variant, and this hasn't been validated in GCC, GCC High or DoD. Resource-account licenses may be free but must still be acquired and assigned.

### Licensing-only assessment

To check licensing without ACS details (for example, before an engagement starts), use either:

```powershell
# With an existing assessment config (tenant, sign-in method and Licensing section)
./Invoke-MigrationAssessment.ps1 -ConfigPath ./config/config.json -Mode Licensing

# Without a config: same parameters as the old TPE-License-Readiness.ps1, plus -TenantId
./Invoke-LicenseReadiness.ps1 -TenantId '<customer-tenant-guid>' -AdditionalPhoneUsers 150 -AdditionalResourceAccounts 20
./Invoke-LicenseReadiness.ps1 -TenantId '<customer-tenant-guid>' -SkipTeamsScan              # no Teams connection
./Invoke-LicenseReadiness.ps1 -TenantId '<customer-tenant-guid>' -SkipUserScan -SkipTeamsScan # SKU inventory only
```

`Invoke-LicenseReadiness.ps1` also takes `-ConfigPath`, `-OutputDirectory` (default `output/licensing-<timestamp>`) and `-AuthMethod Interactive|DeviceCode`; command-line values override the config. It writes the `License-*` files, `Readiness-Report.md`/`.json` and `run-status.json`. A licensing-only run stops if subscribed SKUs can't be read. Unlike the old standalone script, it needs PowerShell 7.2+ and the file names have a `License-` prefix (`SKU-Inventory.csv` → `License-SKU-Inventory.csv`, and so on).

## 5. Optional: approved provisioning

First, obtain plan, number readiness, change-window and rollback approvals. Create the separate input using **one** template:

```powershell
# ACS + D365
Copy-Item ./templates/tpe-provisioning-input.sample.json ./config/tpe-provisioning-input.json
# ACS-only alternative (use instead):
# Copy-Item ./templates/tpe-provisioning-input.acs-teams-only.sample.json ./config/tpe-provisioning-input.json
```

Edit the full JSON. Verify tenant and `changeApproval` (approved), the **actual customer Call Automation/CCaaS application ID**, ACS immutable resource ID and separate Azure ARM resource ID, Resource Account identities, E.164 numbers, Teams number types, policies, emergency locations and Event Grid endpoint/ownership. Prefer `ValidateExisting` for a healthy existing IncomingCall subscription; do not create duplicates. `expiresAtUtc` is optional approval metadata: a past date does not block Preview, WhatIf or Execute. Operators remain responsible for confirming approval and the actual change window.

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
- `Teams-TPE-Change-Journal.json` (real execution only; saved before each write and updated after verification, including failure evidence)

**Validation caveat:** The helper validates JSON parsing and JSON Schema when `Test-Json` is available, not live number ownership or all business conditions. Always inspect live state.

**Result recording:** Each tenant-changing step is recorded with its real outcome (`Done`, `WhatIf`, `Preview`, `Declined` or `Skipped`) in the result CSV `Actions` column and the audit JSON `Actions` list. `Executed` is `True` only when at least one step actually ran, and `RunMode` shows `Preview`, `WhatIf` or `Execute`. Evidence files are written in every mode, including `-WhatIf`.

### Explicit rollback

Real executions now retain a durable before/desired/observed-state journal. A failed/interrupted execution may lack the final CSV/audit, but its journal remains usable for recovery. Never edit or delete saved journals. Another CLI execution must use an input in a **new folder**; an existing journal is never overwritten.

In the web UI, open an **Execute** run, select **Preview rollback**, review the per-step states and hash, then **Execute reviewed rollback**. A separate acknowledgment and `ROLLBACK <exact-tenant-id>` confirmation are required. See the [complete rollback UI guide](web/README.md#rollback-steps-and-actions).

CLI equivalent (replace paths with the actual execution folder):

```powershell
.\Invoke-TeamsTpeRollback.ps1 -JournalPath .\config\Teams-TPE-Change-Journal.json -OutputPath .\output\rollback-review
# Review Rollback-Preview.json and approve its exact hash before execution:
Get-FileHash .\output\rollback-review\Rollback-Preview.json -Algorithm SHA256
.\Invoke-TeamsTpeRollback.ps1 -JournalPath .\config\Teams-TPE-Change-Journal.json `
    -PreviewPath .\output\rollback-review\Rollback-Preview.json `
    -ExpectedPreviewHash '<approved-preview-SHA256>' -OutputPath .\output\rollback-attempt-1 -Execute -Confirm
```

Rollback restores eligible **existing-account** application/ACS associations, direct voice-routing policy assignments (including removing a new direct assignment), and simple primary phone assignments, locations and voice-enable state. It checks immutable account identity and live state before writes, works in reverse dependency order, and skips already restored state. Conflicts block earlier steps on that account; unsupported reversals remain manual. New accounts are retained. Empty prior app/ACS association clearing, multiple/alternate or previously third-party-owned numbers, Event Grid deletion, number moves/porting and D365/license/access changes are not automatically reversed.

Rollback is never triggered automatically on failure. Preserve the cumulative `Teams-TPE-Rollback-Journal.json` beside the original journal. After interruption or `NeedsAttention`, resolve manual/conflicting work and create a **fresh preview and output folder** to resume. Older executions without before-state journals remain manual-only. Teams provides no atomic compare-and-swap; prevent competing changes and validate real calls after recovery. This capability is offline-tested; validate module behavior and recovery in a non-production tenant before production use.

To keep state capture reliable, forward execution uses immutable account IDs and refuses number writes when the requested number belongs to another Teams target or the account has multiple/alternate assignments. Complete those changes through a separately approved workflow; earlier journaled steps may already have run.

## 6. Validate and close

Separately verify Teams Resource Account and number assignment, license, ACS Teams Extension access assignment, Event Grid IncomingCall delivery, application call handling and applicable PSTN/emergency tests. For D365, complete its binding through a separate approved workflow **after** Teams and application validation. Do not release ACS Direct Offer numbers prematurely. Preserve rollback and sanitized change evidence.

## Local web UI (optional)

**Complete reference:** [Web UI user guide](web/README.md) - all fields and actions, step-by-step workflows, Basic/JSON editing, Update versus Reuse, D365 binding, implementation limits and troubleshooting.

The web UI supports read-only assessments and a separate **Migrations** workflow using `Invoke-TeamsTpeProvisioning.ps1`. It runs only on your machine and stores evidence in `output/<run>/`.

You can validate input, run a live read-only preview or run `-Execute -WhatIf`. Approved provisioning of Teams and supported Event Grid subscriptions requires an unused successful preview, matching input hash and explicit tenant confirmation. No separate startup flag is needed. Assessment safety flags remain locked; this does not enable execution from an assessment config or migration plan.

### Requirements

| Need | For | Install |
|---|---|---|
| PowerShell 7.2+ | Everything | See section 3 |
| `Pode` module | The web server | `Install-Module Pode -Scope CurrentUser` |
| `MicrosoftTeams`, `Microsoft.Graph` | Real assessments | See section 3 |
| `Az.Accounts` | Real assessments with D365 enabled | See section 3 |
| `MicrosoftTeams` | Migration preview and execution | See section 3 |
| `Az.Accounts`, `Az.EventGrid` | Migration runs using Event Grid | See section 3 |

You can try the demo without the Teams, Graph or Az modules. The badges at the top right of the page show which modules are installed: green means installed, amber means missing.

### Start, open and stop

From the toolkit root:

```powershell
./web/Start-WebUI.ps1
```

The script prints a link like `http://127.0.0.1:8743/#token=…` and opens it in your default browser.

- **The link is your key.** The part after `#token=` is a random token created each time the server starts. The page needs it to load any data. Don't share the link.
- **Lost the page or opened a new tab?** Copy the `Open:` link from the terminal again. Each browser tab keeps the token only for that tab.
- **Restarted the server?** It creates a new token, so use the new link. Old tabs show an *invalid session token* error.
- **Stop the server** with Ctrl+C in its terminal.

| Option | Use |
|---|---|
| `-Port 8750` | Use a different port. The default is 8743. |
| `-NoBrowser` | Print the link without opening a browser. |

If the port is already in use, usually by an earlier web UI that is still running, the script says so and suggests another port. Stop the old one with Ctrl+C, or start on another port.

### Walkthrough

#### 1. Try it with demo data (optional)

On **Assessments**, select **Generate demo run**. This creates `output/demo-<timestamp>/` from fictional Contoso data, with no sign-in and no network calls. Use it to learn the dashboard or train operators. Demo runs have a **Demo** badge.

#### 2. Create a configuration

1. Open **Configurations** and select **New configuration**.
2. Choose a scenario: **ACS + D365 Contact Center → Teams**, or **ACS → Teams only**.
3. Enter a name, for example `contoso-prod`. It's saved as `config/contoso-prod.json`.

#### 3. Fill in the configuration

The form maps to the same fields as `config/config.json`:

| Section | What to enter |
|---|---|
| Customer and tenant | Customer name, engagement, owner and **tenant ID** |
| Sign-in | How the assessment signs in (see below) |
| Azure Communication Services | Endpoint, **access key**, immutable resource ID, ARM resource ID, subscription ID, API versions |
| Dynamics 365 | Tick if D365 Contact Center is in scope, then the environment URL |
| Licensing | Whether license checks run with assessments, new Phone System users, new resource accounts (blank = from the migration plan), and which scans to run |
| Migration planning | Resource Account domain and prefix, default targets, pilot count, cleanup days |
| Safety flags | Shown locked. `ReadOnly = true`, `AllowExecution = false` and `ReleaseFromACSBeforeMove = false` are enforced on every save. |

**Sign-in methods** (`Auth.Method` in the JSON). All of them request read-only access. Stop if you are asked to approve write permissions.

| Method | How it works | Best for |
|---|---|---|
| Interactive | A browser sign-in window opens for Graph, Teams and, if D365 is enabled, Azure | Your own workstation |
| Device code | The run log shows a code to enter at the Microsoft device login page | When browser pop-ups don't appear |
| Certificate | App-only sign-in with `ClientId` and `CertificateThumbprint` | Unattended runs. The certificate must be in the Windows certificate store. |

**ACS access key:**
- It's stored only in `config/<name>.json` on this machine.
- It's never sent back to the browser. After you save, the field shows *Stored — leave blank to keep*.
- Paste a new key only to replace it.
- `config/*.json` is git-ignored, except the samples.

Select **Save**. A green *Configuration is ready to run* means all required values are present. Otherwise the page lists what to fix.

#### 4. Run an assessment

Select **Run assessment** on the configuration page, or **New assessment** on the Assessments page, then choose:

- **Plan**: the assessment, license readiness and the migration plan. This is the usual choice.
- **Assess**: the assessment and license readiness, without a plan.
- **Licensing only**: license readiness alone. It needs only the tenant ID and sign-in, so it works on a configuration without ACS details. The configuration page also has a **Run licensing only** button.

The run starts in its own PowerShell process, and the page switches to the **Log** tab. Complete any sign-in prompts: browser windows for Interactive, or the code in the log for Device code. When the run ends, the page reloads with the results. Only one assessment or migration can run at a time.

#### 5. Review the results

Check the top of the run page first:

- **Status:** `Succeeded`, `Running`, `Failed` (the reason is shown) or `Interrupted` (the process stopped unexpectedly).
- **Safety markers:** a red *Stop: safety marker problem* means `ReadOnly = true` or `ExecutionAllowed = false` is missing. Don't continue.
- **Summary tiles:** number counts by source, unknown numbers, assessment blockers, plan rows ready, and free Resource Account licenses.
- **Readiness:** the overall verdict and one status per area (ACS numbers, domains, D365, Teams, licensing, migration plan) from the consolidated report.
- **Global gates:** Teams readiness collected, D365 topology, SBC domains verified, the Teams Phone Resource Account SKU and license readiness.

Then work through the tabs:

| Tab | Source file | What to check |
|---|---|---|
| Readiness report | `Readiness-Report.md` / `.json` | The consolidated report. Download it to share with the customer or approvers. |
| Migration plan | `Migration-Plan.csv` / `.json` | Filter **Blocked** and resolve each blocker. Search by number, UPN or blocker text. The **RA license** column shows each row's resource-account license status. |
| Licensing | `License-Readiness-*`, `License-SKU-Inventory.csv` | Licensing verdict, scan status, seat capacity, findings and subscribed SKUs |
| Number reconciliation | `Number-Reconciliation.csv` | Every number has one source model and target. Investigate `Unknown` and any blocking issue. |
| Domains & SBC | `Domain-And-FQDN-Readiness.csv` | Required domains are verified, and Teams gateway collisions are expected. |
| Data collection | `Teams-Readiness-Status.csv`, `D365-Topology-Status.csv` | Every dataset says *Succeeded*. A failed dataset means missing evidence, not success. |
| Customer actions | `Customer-Domain-Steps.md` | Download and send to the domain/DNS owner. |
| Direct Offer prep | `DirectOffer-Porting-Package.csv` | Number-move preparation only. It is not a submitted request. |
| Log | `run.log`, `run.err.log` | Sign-in prompts, progress and errors |
| Files | Everything in the run folder | Download any evidence file |

Fix the blockers, then run a new assessment. Each run gets its own folder, so earlier evidence is kept. Never edit output files to make something look ready.

#### 6. Prepare, preview and execute an approved migration

1. Obtain the approvals in section 5. Open **Migrations** (or **Prepare migration** on a completed, non-demo plan).
2. Import your provisioning JSON, or load the ACS-only / ACS + D365 template. **Basic** (the default) uses the same grouped fields and styling as Configurations, with tenant, change approval, application, ACS, Resource Accounts and Event Grid sections. Add/remove Resource Accounts as needed. Switch to **JSON** for the complete authoritative input, including advanced filters and validation settings. Both views edit the same draft; switching views preserves unexposed settings and makes no changes by itself. Invalid JSON stays in JSON view with an error instead of being discarded. Replace all example values. The UI never infers approval from assessment readiness or automatically promotes assessment configuration into provisioning input. A past `expiresAtUtc` date is not a run blocker.
3. Select **Validate input** for shared JSON Schema and consistency checks. These are not live number-ownership checks. Drafts remain only in page memory until reload; previewing persists the exact input. Do not include credentials or secret-bearing endpoint URLs.
4. Select **Run preview** and complete Teams sign-in and, for Event Grid, Azure sign-in for the specified tenant/subscription. Review the log and action audit. **Run WhatIf** is also available, but only a successful **Preview** can authorize the execution workflow.
5. Download the exact saved input and obtain peer approval for its displayed SHA-256. A changed input requires a new preview. The input, log, CSV and audit are saved together under `output/migration-<timestamp>/`, including in preview/WhatIf mode.
6. Confirm the approved change window and rollback plan before execution. No server restart is needed to move from preview to execution.
7. Open the approved preview, select **Execute approved preview**, acknowledge the approval/readiness/rollback checks and type `EXECUTE <exact-tenant-id>`. The server rechecks the preview status, audit, input hash and approval status, then executes a new copy of that exact snapshot. Approval expiry dates are not enforced. It does not execute the current editor draft. Browser confirmation replaces per-action terminal confirmations.
8. Review the action outcomes and evidence. Each preview can be used for execution only once, including if execution fails or is interrupted. There is no automatic retry or rollback on failure: inspect live state and use **Preview rollback** for separately confirmed recovery. **Succeeded** means the script completed, not that migration is finished.

The script's existing scope still applies: number moves/porting, license assignment, Teams Extension access assignment, endpoint handshake, IncomingCall and PSTN/emergency tests, and D365 binding remain separate approved gates (section 6). No ACS numbers are released by this workflow.

### Where data is stored

| Path | Contents |
|---|---|
| `config/<name>.json` | Your configurations, including the ACS access key. Git-ignored. |
| `output/<run>/` | One folder per run: a timestamp, or `demo-<timestamp>` for demo runs |
| `output/<run>/config-used.json` | The configuration used for the run, with the access key masked |
| `output/<run>/run.log`, `run.err.log` | Run output and errors |
| `output/<run>/run-status.json` | Run status shown in the UI |
| `output/migration-<timestamp>/tpe-provisioning-input.json` | Exact authoritative input for a migration run, preserved with its SHA-256 |
| `output/migration-<timestamp>/Teams-TPE-Provisioning-*` | Provisioning result CSV and action audit JSON |

Runs started from the command line also appear in the list, with their real outcome from `run-status.json`. They have no log in the UI because their output went to the terminal. Folders from older toolkit versions have no status file; they show as *Succeeded* only when every expected evidence file exists, and as *Incomplete* otherwise.

### Security

- Listens on `127.0.0.1` only, so other machines can't connect.
- Every API call must carry the session token. Requests with an unexpected `Host` header are refused, which blocks DNS-rebinding attacks from other websites.
- Uses a strict Content Security Policy. Pages load no external scripts, fonts or CDNs.
- Request names are checked so the API can read and write only inside `config/` and `output/`.
- The ACS key never leaves this machine and is never returned to the browser.

### Troubleshooting

| Symptom | What to do |
|---|---|
| *Port … is already in use* | Another web UI is still running. Stop it with Ctrl+C, or start with `-Port 8744`. |
| *Session link required* or *invalid session token* | Open the latest `Open:` link from the terminal. The token changes on every restart. |
| *Microsoft.Graph PowerShell SDK is required* (run failed) | Install the modules in section 3, then run again. |
| Configuration shows *to fix* | Open it and read the list at the top. Common causes: tenant ID missing, or the key still `REPLACE_ME`. |
| Run stuck on *Running* | Check the **Log** tab for a sign-in prompt or device code. If the process ended unexpectedly, the status changes to *Interrupted*. |
| Sign-in window doesn't appear | Set **Sign-in** to *Device code* and run again. |
| A dataset failed in **Data collection** | Read the error, usually a missing role or permission, then fix access and run again. |

### Tests

```powershell
Invoke-Pester ./tests                      # offline: no tenant or network access
./tools/New-DemoAssessment.ps1 -OutputPath ./output/demo-manual
```

**Next:** Follow [Runbook.md](Runbook.md) for gates, stop conditions, troubleshooting, sign-off and rollback.

**Provenance:** Consolidated from the four supplied v7 customer documents and aligned with the available v9 toolkit source and administrator guide. The scripts were not run against a customer tenant during this documentation review. Verify your delivered package's templates and schema before production use.
