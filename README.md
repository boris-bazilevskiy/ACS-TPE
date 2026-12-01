# ACS, D365 Contact Center, and Teams Migration Toolkit v7

Customer documentation:

- `README-CUSTOMER-v7.md`
- `EXECUTION-RUNBOOK-v7.md`

Version 7 uses `tpe-provisioning-input.json` as the single authoritative persisted source for the provisioning phase. See `schema/AUTHORITY.md` for the authority boundary and `schema/tpe-provisioning-input.schema.json` for the formal contract.


## ACS-to-Teams-only mode

Set `D365.Enabled` to `false` to assess and plan a standalone ACS-to-Teams migration. In this mode, D365 authentication and topology queries are skipped, `D365Status` and the D365 global gate are reported as `NotApplicable`, and missing D365 records do not block number readiness. Use `workloadMode: ACS-Teams-Only` in the provisioning input and set `d365Binding` to `null` or omit it.
