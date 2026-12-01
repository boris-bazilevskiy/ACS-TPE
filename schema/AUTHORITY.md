# Provisioning authority boundary

`tpe-provisioning-input.json` is the single authoritative persisted source for the write phase.

The provisioning command does not read:

- `config.json`
- `Migration-Plan.json`
- Assessment CSV files
- Environment variables for tenant, application, Resource Account, phone, ACS, or Event Grid configuration

Runtime switches such as `-Execute`, `-Confirm`, and `-WhatIf` control whether the already-approved input is applied. They do not supply configuration data.

The audit output records the SHA-256 hash of the exact input file used. Any change to the input after approval creates a different hash and should require reapproval.
