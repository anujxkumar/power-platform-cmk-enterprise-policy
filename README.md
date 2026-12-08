# Power Platform customer-managed keys (CMK) with an enterprise policy

> **Use this when:** Dataverse environments must be encrypted with the organisation's **own key** from Azure Key Vault, or a CMK environment operation is **running for hours or has failed** and you need evidence of what happened.
> **Platforms:** Power Platform admin center, Managed Environments, Azure Key Vault (or Managed HSM), Microsoft.PowerPlatform enterprise policies, Azure Activity Log, Az PowerShell  ·  **Effort:** 2–4 h setup; encryption itself can take days  ·  **Risk:** High (a lost or inaccessible key disables environments)

## Repository contents
| Path | What it is |
|---|---|
| [`docs/setup-step-by-step.md`](docs/setup-step-by-step.md) | Key Vault, key, resource provider, enterprise policy, IAM, admin read access, add environments |
| [`docs/troubleshooting-long-running-operations.md`](docs/troubleshooting-long-running-operations.md) | What to collect, where to look and in which order when "add environment" runs for hours or fails |
| [`docs/operations-and-risks.md`](docs/operations-and-risks.md) | Key expiry, rotation, separation of duties, removing CMK, monitoring |
| [`scripts/Test-CmkKeyVault.ps1`](scripts/Test-CmkKeyVault.ps1) | Checks the vault and key against CMK requirements and shows who has crypto access |
| [`scripts/Get-EnterprisePolicyActivity.ps1`](scripts/Get-EnterprisePolicyActivity.ps1) | Pulls the Activity Log for a policy (or the vault) over a full window, groups by correlation ID, flags failures, exports CSV/JSON |
| [`scripts/Get-EnterprisePolicy.ps1`](scripts/Get-EnterprisePolicy.ps1) | Lists enterprise policies with their identity, key and linked environments |
| [`scripts/Build-CmkKeysAndPolicies.ps1`](scripts/Build-CmkKeysAndPolicies.ps1) | Script used in the engagement: one key + rotation policy + enterprise policy per environment group, vault access for each policy identity, Reader on the policies for the admin group |
| [`templates/enterprise-policy-template.json`](templates/enterprise-policy-template.json) | ARM template the script deploys (policyName, location, keyVaultId, keyName) |
| [`templates/enterprise-policy-cmk.json`](templates/enterprise-policy-cmk.json) | Same resource as a stand-alone template for *Deploy a custom template* in the portal |
| [`docs/cmk-checks.md`](docs/cmk-checks.md) | KQL for key wrap/unwrap by the policy identity, Resource Graph query for policies, Reader assignment, PowerShell to confirm an environment is on CMK |
| [`templates/incident-record.md`](templates/incident-record.md) | Fill-in record for a failed or stuck CMK operation (for Microsoft support) |

---

## 1. Overview & scope
~~~text
Key Vault (soft delete + purge protection, RSA 2048/3072 key)
     ▲  Key Vault Crypto Service Encryption User
     │
Enterprise policy (Microsoft.PowerPlatform/enterprisePolicies, kind Encryption)
     │  system-assigned managed identity; Power Platform admins get Reader on it
     ▼
Power Platform admin center → Security → Customer-managed encryption key
     → policy → Add environments (Managed Environments, same region)
~~~
Covers: building it correctly, and investigating when an environment operation runs very long or fails.

## 2. Review / discovery
| Check | Why |
|---|---|
| Environments are **Managed Environments**, not trial/Teams | Only managed environments can be added |
| Environment **region** (e.g. United States) | The policy and resource group must match the Power Platform region |
| Key Vault: soft delete + **purge protection**, permission model (RBAC vs access policies), network (public / private endpoint) | Hard requirements and the commonest access failure |
| Key: RSA 2048/3072, enabled, **expiry date** | An expired key takes encrypted environments down |
| Who is Key Vault admin vs Power Platform admin? | Separation of duties |
| `Microsoft.PowerPlatform` resource provider registered on the subscription | Needed to create the policy |

## 3. Planning
- One policy per key / region. Name policies so environment and purpose are obvious (e.g. `ep-cmk-prod-us`).
- Pilot with a **non-production managed environment** first.
- Schedule the add-environment operation in a quiet window: Microsoft documents that encryption **can take up to four days**, and that a failed run leaves data on the Microsoft-managed key and can be re-run.
- Record the vault, key version, policy resource ID and correlation IDs from the start (template in [`templates/incident-record.md`](templates/incident-record.md)).

## 4. Deployment / configuration
[`docs/setup-step-by-step.md`](docs/setup-step-by-step.md). Run [`scripts/Test-CmkKeyVault.ps1`](scripts/Test-CmkKeyVault.ps1) before adding any environment.

## 5. Validation & testing
- PPAC → Customer-managed encryption key → **Environment with policies**: status *Enabled* / encryption complete.
- Environment works normally (open apps, run a flow).
- Activity Log shows the policy write **and** the identity's role assignment on the vault.

## 6. Rollback
Remove the environment from the policy → it returns to the Microsoft-managed key. **The environment is disabled while this runs.** Keep the key, vault and the policy's permissions for at least 30 days afterwards (needed for restores).

## 7. Findings & exceptions (from an investigation)
| # | Finding | Action |
|---|---|---|
| F1 | One environment's add operation **failed after about nine hours**; the top-level result had no useful detail | Collect correlation IDs and the full Activity Log window ([troubleshooting guide](docs/troubleshooting-long-running-operations.md)); open a Microsoft support case with the incident record |
| F2 | Activity Log for the policy showed only successful *Create or Update Enterprise Policy* events | A successful policy write **does not** prove the environment operation succeeded; that status lives in PPAC and the environment's operation history |
| F3 | The vault had several managed identities with *Key Vault Crypto Service Encryption User* (one per policy/environment) | Map each identity to its policy; remove stale assignments only after the 30-day window |
| F4 | Root cause of F1 was not established in the material available | Kept as an open item; the guide lists the checks to run before retrying |

## 8. Lessons learned
1. Start with **non-prod** and record IDs before you click anything.
2. Check key **expiry** and vault **network** settings first; they are the usual reasons the service can't reach the key.
3. Don't retry blindly. Capture the evidence first, then re-run the add operation.
4. Keep Key Vault admins and Power Platform admins separate.

## 9. Handover
Policy resource IDs, vault + key + version, key expiry and alert, role assignments, environments per policy, incident records, rotation procedure.
