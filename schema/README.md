# TPE provisioning input schema

Use `tpe-provisioning-input.schema.json` as the contract between assessment, customer approval, and execution.

## Required sections

- `changeApproval`: binds execution to an approved plan and change record.
- `application`: identifies the customer/CCaaS Call Automation application ID.
- `acs`: identifies the ACS endpoint and immutable ID (a GUID), optionally the Azure ARM resource ID (`azureResourceId`, needed for Event Grid), and declares the Teams Extension access-assignment behavior.
- `resourceAccounts`: contains one or more explicit Resource Account, license, phone assignment, and optional D365 binding records.
- `eventGrid`: declares whether to validate, create, or update incoming-call delivery.

## Safe defaults

- Prefer `ValidateOnly` or `ValidateExisting` during assessment.
- Use `CreateIfMissing` only after approval.
- Do not use `UpdateExisting` until the existing subscription owner and endpoint have been confirmed.
- Keep D365 binding at `ValidateOnly` until Teams inbound calling succeeds.

## Validation

```powershell
./Test-TpeProvisioningInput.ps1 `
  -InputPath ./templates/tpe-provisioning-input.sample.json
```
