# ACS and Dynamics 365 Contact Center to Microsoft Teams Migration Toolkit v7

## Overview

This toolkit helps your organization assess, plan, and, after explicit approval, provision selected Microsoft Teams Phone Extensibility configuration for an Azure Communication Services and Dynamics 365 Contact Center migration.

Version 7 separates the workflow into two safety boundaries:

1. **Assessment and planning**, which is read-only.
2. **Approved provisioning**, which can create or update selected Teams configuration from a single authoritative input file.

The provisioning phase does not read values from the assessment configuration, migration-plan JSON, CSV exports, or environment variables. It uses only the validated `tpe-provisioning-input.json` file.

## Supported scenarios

The assessment supports:

- ACS Direct Routing to Teams Direct Routing
- ACS Direct Offer to Teams Calling Plan
- Mixed Direct Routing and Direct Offer deployments
- D365 Contact Center number and topology reconciliation
- Microsoft 365 domain validation for Direct Routing
- Teams Resource Account, number assignment, routing, licensing, and emergency-location readiness
- Event Grid IncomingCall subscription validation and optional creation

## Safety model

### Read-only assessment

The assessment does not modify:

- Azure Communication Services
- Dynamics 365
- Microsoft 365 domains
- Microsoft Teams
- Phone-number assignments
- Event Grid subscriptions

### Approved provisioning

The provisioning phase can perform explicitly requested operations contained in the authoritative input, including:

- Create a Teams Resource Account
- Reuse or update an existing Resource Account
- Associate the Resource Account with the approved application ID and ACS immutable resource ID
- Synchronize the Resource Account
- Assign a Direct Routing, Calling Plan, or Operator Connect number
- Apply a Voice Routing Policy when specified
- Validate an existing Event Grid subscription
- Create a missing IncomingCall Event Grid subscription when explicitly requested

The provisioning phase currently does not automatically:

- Assign the Teams Phone Resource Account license
- Create the ACS Teams Extension access assignment
- Update an existing Event Grid subscription
- Prove endpoint handshake or application-level IncomingCall handling
- Update D365 number bindings
- Release an ACS number
- Submit an ACS-to-Teams number-migration request

These remain separate gates because they require additional ownership, authorization, or production validation.

## Package contents

```text
Invoke-MigrationAssessment.ps1
Invoke-TeamsTpeProvisioning.ps1
Test-TpeProvisioningInput.ps1
README-CUSTOMER-v7.md
EXECUTION-RUNBOOK-v7.md

config/
  config.sample.json

schema/
  tpe-provisioning-input.schema.json
  AUTHORITY.md
  README.md

templates/
  tpe-provisioning-input.sample.json
  Migration-Plan.template.json
  Migration-Plan.template.csv
  Porting-Package.template.csv
  Customer-Domain-Actions.template.md
  Approval-Checklist.template.md

src/
  MigrationToolkit.psm1
  D365Topology.psm1
  TeamsReadiness.psm1
  MigrationPlan.psm1
```

## Administrative roles

Your organization might split responsibilities across several administrators.

| Role | Responsibility |
|---|---|
| Change owner | Approves the exact provisioning input and change window |
| ACS administrator | Confirms ACS resource identity and number inventory |
| Teams administrator | Reviews Resource Accounts, assignments, routing, and policies |
| Application owner | Supplies the correct Entra application ID and incoming-call endpoint |
| D365 administrator | Validates the D365 number, workstream, and queue mappings |
| Domain and DNS administrator | Resolves domain, DNS, and certificate prerequisites |
| Network and SBC owner | Confirms Teams Direct Routing readiness |
| Security owner | Reviews permissions, secrets, endpoints, and audit evidence |

## Prerequisites

### PowerShell

- PowerShell 7.2 or later
- MicrosoftTeams module
- Microsoft.Graph modules used by assessment
- Az.Accounts
- Az.EventGrid when Event Grid validation or creation is required

```powershell
Install-Module MicrosoftTeams -Scope CurrentUser
Install-Module Microsoft.Graph -Scope CurrentUser
Install-Module Az.Accounts -Scope CurrentUser
Install-Module Az.EventGrid -Scope CurrentUser
```

Use your organization's approved module-management process on controlled systems.

### Access

The operator needs permission appropriate to the selected phase:

- Read access to ACS and D365 for assessment
- Microsoft 365 domain and license read access
- Teams telephony read access
- Teams Resource Account and number-management rights for provisioning
- Azure Event Grid read or create rights when applicable

Use least privilege and a dedicated change window for provisioning.

## Phase 1: Run assessment and planning

### Configure assessment

Copy and edit the assessment sample:

```powershell
Copy-Item ./config/config.sample.json ./config/config.json
```

Protect the ACS key. Do not commit `config.json` to source control.

### Authenticate

```powershell
Connect-AzAccount -Tenant "<tenant-id>"
```

### Run

```powershell
./Invoke-MigrationAssessment.ps1 `
  -ConfigPath ./config/config.json `
  -Mode Plan
```

Each run creates a timestamped folder under `output`.

### Review

Start with:

1. `Assessment-Summary.json`
2. `Number-Reconciliation.csv`
3. `Domain-And-FQDN-Readiness.csv`
4. `D365-Topology-Status.csv`
5. `Teams-Readiness-Status.csv`
6. `Migration-Plan.csv`
7. `Migration-Plan.json`
8. `DirectOffer-Porting-Package.csv`

A `Ready` assessment result means that the available checks found no blocker. It is not authorization to make changes.

## Phase 2: Create the authoritative provisioning input

Copy the sample:

```powershell
Copy-Item `
  ./templates/tpe-provisioning-input.sample.json `
  ./config/tpe-provisioning-input.json
```

Populate the approved values for:

- Tenant ID
- Plan ID and change record
- Approval owner and validity window
- Application ID
- ACS endpoint and immutable resource ID
- Resource Account UPN and operation
- Resource Account license intent
- Phone number and PSTN type
- Emergency location when required
- Voice Routing Policy for Direct Routing
- Event Grid subscription intent and endpoint
- Optional D365 binding

The same application ID and ACS immutable ID are repeated for each Resource Account intentionally. The validation step rejects conflicting mappings.

## Phase 3: Validate the input

```powershell
./Test-TpeProvisioningInput.ps1 `
  -InputPath ./config/tpe-provisioning-input.json
```

Validation checks the schema, E.164 formatting, GUIDs, approval record, supported values, HTTPS endpoint, IncomingCall event type, and undeclared properties.

After validation, calculate and record the input hash:

```powershell
Get-FileHash `
  ./config/tpe-provisioning-input.json `
  -Algorithm SHA256
```

Attach the hash to the change record. If the file changes, obtain approval for the new hash.

## Phase 4: Preview provisioning

Preview without changes:

```powershell
./Invoke-TeamsTpeProvisioning.ps1 `
  -InputPath ./config/tpe-provisioning-input.json
```

Use PowerShell `WhatIf` to exercise the execution path without applying changes:

```powershell
./Invoke-TeamsTpeProvisioning.ps1 `
  -InputPath ./config/tpe-provisioning-input.json `
  -Execute `
  -WhatIf
```

Review every Resource Account, application ID, ACS resource ID, phone number, PSTN type, routing policy, and Event Grid action.

## Phase 5: Execute approved provisioning

Run only during the approved change window:

```powershell
./Invoke-TeamsTpeProvisioning.ps1 `
  -InputPath ./config/tpe-provisioning-input.json `
  -Execute `
  -Confirm
```

The script records:

- `Teams-TPE-Provisioning-Result.csv`
- `Teams-TPE-Provisioning-Audit.json`
- SHA-256 hash of the exact input file
- Plan ID and change reference
- Execution state
- Event Grid validation state
- Completion time

## Post-provisioning gates

Provisioning is not complete until the following are validated:

- [ ] Teams Phone Resource Account license is present
- [ ] Number is assigned to the intended Resource Account
- [ ] Application ID and ACS resource association are correct
- [ ] Teams Extension access assignment exists
- [ ] Event Grid endpoint validation has succeeded
- [ ] A real IncomingCall event reaches the intended application
- [ ] The application answers or routes a test call
- [ ] D365 is synchronized and bound to the intended workstream
- [ ] Inbound, outbound, IVR, queue, transfer, recording, and emergency tests pass as applicable
- [ ] Rollback remains available through the approved stabilization period

## Credentials and sensitive data

Never include these in shared support packages:

- ACS access keys
- OAuth access tokens
- Application secrets or certificates
- Customer callback secrets
- Unnecessary caller or agent information

Sanitize configuration and output before sharing them outside the approved customer team.

## Support package

When requesting help, provide:

- Toolkit version
- Sanitized authoritative input
- SHA-256 input hash
- Provisioning audit JSON
- Provisioning result CSV
- Relevant assessment status files
- Sanitized error text
- Affected Resource Account UPN, number, or SBC FQDN

Do not provide secrets.


## ACS-to-Teams-only mode

Set `D365.Enabled` to `false` to assess and plan a standalone ACS-to-Teams migration. In this mode, D365 authentication and topology queries are skipped, `D365Status` and the D365 global gate are reported as `NotApplicable`, and missing D365 records do not block number readiness. Use `workloadMode: ACS-Teams-Only` in the provisioning input and set `d365Binding` to `null` or omit it.
