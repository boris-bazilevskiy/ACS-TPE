# Customer actions: Microsoft 365 domain validation

- **ACS SBC FQDN:** `sbc1.voice.contoso.com`
- **Required domain:** `voice.contoso.com`
- **Status:** `Missing`

1. Sign in to Microsoft 365 admin center as Domain Name Administrator or Global Administrator.
2. Go to **Settings > Domains** and select **Add domain**.
3. Enter the exact required domain.
4. Add the TXT verification record to authoritative DNS.
5. Wait for propagation and select **Verify**.
6. Rerun the assessment. Do not activate the Teams PSTN gateway until status is `VerifiedExactDomain`.
