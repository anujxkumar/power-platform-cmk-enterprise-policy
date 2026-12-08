# Troubleshooting a long-running or failed CMK operation

**Goal:** collect enough evidence to fix the cause or give Microsoft support everything in one go. Don't retry until steps 1–4 are done.

## 1. Pin down what failed
| Item | Where |
|---|---|
| Environment name + ID | PPAC → environment → Details |
| Policy resource ID | Azure → enterprise policy → JSON view |
| Start time / failure time (UTC) | Your notes, PPAC status |
| Operation status text | PPAC → Customer-managed encryption key → Environment with policies |
| Correlation IDs | Activity Log (step 2) |

## 2. Activity Log over the **whole** window
The default view and short queries miss the start of a multi-hour operation. Query from before the start to now:
~~~powershell
.\scripts\Get-EnterprisePolicyActivity.ps1 -ResourceId '<policy-resource-id>' -StartTime '2026-11-20T06:00Z' -EndTime (Get-Date) -OutDir .\evidence
.\scripts\Get-EnterprisePolicyActivity.ps1 -ResourceId '<key-vault-resource-id>' -StartTime '2026-11-20T06:00Z' -OutDir .\evidence
~~~
Look for:
- `Microsoft.PowerPlatform/enterprisePolicies/write` Started / Succeeded / **Failed**, with `SubStatus` and `Properties.statusMessage`.
- Role assignment writes/deletes on the vault during the window.
- Key Vault changes (network rules, access policy, key update/disable).
Remember: a *Succeeded* policy write is **not** the environment encryption result.

## 3. Key Vault health
~~~powershell
.\scripts\Test-CmkKeyVault.ps1 -VaultName kv-pp-cmk-01 -KeyName pp-cmk-key -PolicyName ep-cmk-prod-us -PolicyResourceGroup rg-pp-cmk
~~~
Checks: vault exists and not soft-deleted; soft delete + purge protection; key **enabled**, not expired, RSA 2048/3072; key version the policy references; firewall (public access, trusted services bypass, private endpoint); the policy identity has *Key Vault Crypto Service Encryption User*.

## 4. Key Vault logs (if diagnostic settings exist)
~~~kusto
AzureDiagnostics
| where ResourceProvider == "MICROSOFT.KEYVAULT" and TimeGenerated between (datetime(2026-11-20 06:00) .. now())
| where OperationName in ("KeyWrap","KeyUnwrap","KeyGet","Authentication")
| summarize count() by OperationName, ResultType, httpStatusCode_d, CallerIPAddress, bin(TimeGenerated, 30m)
~~~
403s from the policy identity = permission or firewall; no calls at all = the service never reached the vault.

## 5. Power Platform side
- PPAC environment **History** / operations for the environment.
- Is the environment still a Managed Environment? Same region as the policy?
- Any other operation running on the environment (backup restore, copy, region move) at the same time?

## 6. Decide
| Evidence | Action |
|---|---|
| Key disabled/expired, or role missing | Fix, wait 15–30 min, re-run **Add environments** |
| Firewall blocked (403 from service) | Enable trusted-services bypass / fix private endpoint, re-run |
| Nothing wrong on the Azure side, operation failed | Re-run once (Microsoft documents that a failed add leaves data on the Microsoft key and can be re-run) |
| Fails again | Support case with [`templates/incident-record.md`](../templates/incident-record.md) and the exported evidence |
