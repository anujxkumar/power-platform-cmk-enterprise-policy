# Power Platform customer-managed keys (CMK) with an enterprise policy

> **Use this when:** Dataverse environments must be encrypted with the organisation's **own key** from Azure Key Vault, or a CMK environment operation is **running for hours or has failed** and you need evidence of what happened.
> **Platforms:** Power Platform admin center, Managed Environments, Azure Key Vault (or Managed HSM), Microsoft.PowerPlatform enterprise policies, Azure Activity Log, Az PowerShell · **Effort:** 2–4 h setup; encryption itself can take days · **Risk:** High (a lost or inaccessible key disables environments)

> [!NOTE]
> **In plain words:** By default Microsoft holds the key that encrypts your Power Platform data. Some organisations must hold that key themselves, in their own Azure Key Vault. This guide sets that up and explains what to check when the encryption step runs for hours or fails. If the key is lost, the data locks, so the guide also covers protecting the key.
>
> **Who it helps:** Regulated organisations with strict encryption rules.  
> **What you end up with:** Environments encrypted with your own key, with evidence for every step.  
> **Real-world size:** 2–4 hours to set up; the encryption itself can take days. High risk if the key is lost.

**At a glance**

```mermaid
flowchart LR
  KV["Azure Key Vault<br/>customer key"] --> EP["Enterprise policy<br/>managed identity"]
  EP --> ENV["Dataverse<br/>environments"]
  ENV --> ENC["Data encrypted<br/>with own key"]
```

## Contents
- [Repository files](#repository-files)
- [1. How it works](#1-how-it-works)
- [2. Review / discovery](#2-review--discovery)
- [3. Planning](#3-planning)
- [4. Deployment, step by step](#4-deployment-step-by-step)
- [5. Validation & testing](#5-validation--testing)
- [6. Troubleshooting a long-running or failed operation](#6-troubleshooting-a-long-running-or-failed-operation)
- [7. Operations](#7-operations)
- [8. Rollback](#8-rollback)
- [9. Findings & exceptions](#9-findings--exceptions)
- [10. Lessons learned](#10-lessons-learned)
- [References](#references)

## Repository files
| Path | What it is | Used in |
|---|---|---|
| [`scripts/Build-CmkKeysAndPolicies.ps1`](scripts/Build-CmkKeysAndPolicies.ps1) | One key + rotation policy + enterprise policy per environment group, vault access for each policy identity, Reader on the policies for the admin group (idempotent) | [Steps 3–6](#step-3--keys) |
| [`templates/enterprise-policy-template.json`](templates/enterprise-policy-template.json) | ARM template the script deploys (`policyName`, `location`, `keyVaultId`, `keyName`) | [Step 4](#step-4--enterprise-policy) |
| [`templates/enterprise-policy-cmk.json`](templates/enterprise-policy-cmk.json) | Same resource as a stand-alone template for *Deploy a custom template* in the portal | [Step 4](#step-4--enterprise-policy) |
| [`scripts/Test-CmkKeyVault.ps1`](scripts/Test-CmkKeyVault.ps1) | Checks the vault and key against CMK requirements and shows who has crypto access | [Step 7](#step-7--check-the-vault-before-adding-environments) |
| [`scripts/Get-EnterprisePolicy.ps1`](scripts/Get-EnterprisePolicy.ps1) | Lists enterprise policies with their identity, key and linked environments | [Section 5](#5-validation--testing) |
| [`scripts/Get-EnterprisePolicyActivity.ps1`](scripts/Get-EnterprisePolicyActivity.ps1) | Pulls the Activity Log for a policy (or the vault) over a full window, groups by correlation ID, flags failures, exports CSV/JSON | [Step 9](#step-9--add-environments), [Section 6](#6-troubleshooting-a-long-running-or-failed-operation) |
| [`docs/cmk-checks.md`](docs/cmk-checks.md) | KQL for key wrap/unwrap, Resource Graph query for policies, Reader assignment, PowerShell to confirm an environment is on CMK | [Section 5](#5-validation--testing) |
| [`templates/incident-record.md`](templates/incident-record.md) | Fill-in record for a failed or stuck CMK operation (for Microsoft support) | [Section 6](#6-troubleshooting-a-long-running-or-failed-operation) |
| [`docs/setup-step-by-step.md`](docs/setup-step-by-step.md), [`docs/troubleshooting-long-running-operations.md`](docs/troubleshooting-long-running-operations.md), [`docs/operations-and-risks.md`](docs/operations-and-risks.md) | The original setup, troubleshooting and operations notes this README is based on | — |

---

## 1. How it works
~~~text
Key Vault (soft delete + purge protection, RSA 2048/3072 key)
▲ Key Vault Crypto Service Encryption User
│
Enterprise policy (Microsoft.PowerPlatform/enterprisePolicies, kind Encryption)
│ system-assigned managed identity; Power Platform admins get Reader on it
▼
Power Platform admin center → Security → Customer-managed encryption key
→ policy → Add environments (Managed Environments, same region)
~~~

## 2. Review / discovery
| Check | Why |
|---|---|
| Environments are **Managed Environments**, not trial/Teams | Only managed environments can be added |
| Environment **region** (for example United States) | The policy and resource group must match the Power Platform region |
| Key Vault: soft delete + **purge protection**, permission model (RBAC vs access policies), network (public / private endpoint) | Hard requirements, and the commonest access failure |
| Key: RSA 2048/3072, enabled, **expiry date** | An expired key takes encrypted environments down |
| Who is Key Vault admin vs Power Platform admin? | Separation of duties |
| `Microsoft.PowerPlatform` resource provider registered on the subscription | Needed to create the policy |

## 3. Planning
- One policy per key and region. Name policies so environment and purpose are obvious (for example `EP-AppEnv-Prod`, key `key-AppEnv-Prod`).
- Pilot with a **non-production managed environment** first.
- Schedule *Add environments* in a quiet window: Microsoft documents that encryption **can take up to four days**, and that a failed run leaves data on the Microsoft-managed key and can be re-run.
- Record the vault, key version, policy resource ID and correlation IDs from the start ([`templates/incident-record.md`](templates/incident-record.md)).
- Key custodian (runs the build) needs **Key Vault Administrator** on the vault and Owner (or User Access Administrator) on the resource groups.

---

## 4. Deployment, step by step

### Step 1 – Register the resource provider (once per subscription)
```powershell
Connect-AzAccount
Set-AzContext -SubscriptionId <subscription-id>
Register-AzResourceProvider -ProviderNamespace Microsoft.PowerPlatform
```
(Portal: Subscriptions → sub → **Resource providers** → `Microsoft.PowerPlatform` → Register.)

### Step 2 – Resource group and Key Vault
Use an Azure region inside the Power Platform region (for example Central US for *United States*), **soft delete** and **purge protection** on, permission model **Azure RBAC**:
```powershell
New-AzResourceGroup -Name rg-pp-cmk -Location centralus
New-AzKeyVault -Name kv-pp-cmk-01 -ResourceGroupName rg-pp-cmk -Location centralus `
    -EnablePurgeProtection -EnableRbacAuthorization
```
Private endpoint / disabled public access is supported: also tick **Allow trusted Microsoft services to bypass this firewall**.

### Step 3 – Keys
Generate an RSA **2048 or 3072** key per policy. If you set an expiry date, create an alert well before it.
```powershell
Add-AzKeyVaultKey -VaultName kv-pp-cmk-01 -Name key-AppEnv-Test -Destination Software -KeyType RSA -Size 3072
```
Or let [`Build-CmkKeysAndPolicies.ps1`](scripts/Build-CmkKeysAndPolicies.ps1) create all keys **with a rotation policy** (Steps 3–6 in one run). Edit its parameters first:
```powershell
param(
    [string]$SubscriptionId      = '<subscription ID>',
    [string]$VaultResourceGroup  = 'rg-keyvault01',
    [string]$VaultName           = 'kv-pp-cmk-01',
    [string]$PolicyResourceGroup = 'rg-policy',
    [string]$Location            = 'unitedstates',   # Power Platform region
    [int]   $KeySize             = 3072,
    [string]$AdminGroupObjectId  = '<object ID of the Power Platform admins group>',
    [hashtable]$Policies = @{ 'EP-AppEnv-Test' = 'key-AppEnv-Test'; 'EP-AppEnv-Prod' = 'key-AppEnv-Prod' }
)
```
```powershell
Install-Module Az.Accounts, Az.KeyVault, Az.Resources -Scope CurrentUser   # first time only
.\scripts\Build-CmkKeysAndPolicies.ps1
```
It's safe to re-run: existing keys, policies and assignments are skipped.

### Step 4 – Enterprise policy
If you didn't use the script: Azure portal → **Deploy a custom template** → *Build your own template* → paste [`templates/enterprise-policy-cmk.json`](templates/enterprise-policy-cmk.json) and fill in:
- policy name and Power Platform **location** (for example `unitedstates`),
- **keyVaultId** (vault → Overview → JSON view → Resource ID),
- **keyName**.

From PowerShell with [`enterprise-policy-template.json`](templates/enterprise-policy-template.json):
```powershell
$kv = Get-AzKeyVault -VaultName kv-pp-cmk-01
New-AzResourceGroupDeployment -ResourceGroupName rg-policy -TemplateFile .\templates\enterprise-policy-template.json `
    -TemplateParameterObject @{ policyName = 'EP-AppEnv-Test'; location = 'unitedstates'; keyVaultId = $kv.ResourceId; keyName = 'key-AppEnv-Test' }
```
The policy gets a **system-assigned managed identity**.

### Step 5 – Give the policy access to the key
Key Vault → **Access control (IAM)** → Add role assignment → **Key Vault Crypto Service Encryption User** → member = the enterprise policy → Review + assign.
```powershell
$ep = Get-AzResource -ResourceGroupName rg-policy -Name EP-AppEnv-Test -ResourceType Microsoft.PowerPlatform/enterprisePolicies
New-AzRoleAssignment -ObjectId $ep.Identity.PrincipalId -RoleDefinitionName 'Key Vault Crypto Service Encryption User' -Scope $kv.ResourceId
```
(Access-policy vaults instead: *Get*, *Wrap Key* and *Unwrap Key* on keys.)

### Step 6 – Let Power Platform admins see the policy
Enterprise policy → **Access control (IAM)** → **Reader** for the Power Platform admins group:
```bash
az role assignment create --assignee-object-id <group object ID> --assignee-principal-type Group --role Reader \
  --scope $(az resource show -g rg-policy -n EP-AppEnv-Test --resource-type Microsoft.PowerPlatform/enterprisePolicies --query id -o tsv)
```

### Step 7 – Check the vault before adding environments
Run [`Test-CmkKeyVault.ps1`](scripts/Test-CmkKeyVault.ps1):
```powershell
.\scripts\Test-CmkKeyVault.ps1 -VaultName kv-pp-cmk-01 -KeyName key-AppEnv-Test -PolicyName EP-AppEnv-Test -PolicyResourceGroup rg-policy
```
It checks: vault exists and isn't soft-deleted; soft delete + purge protection; key enabled, not expired, RSA 2048/3072; firewall (public access, trusted-services bypass, private endpoint); the policy identity has *Key Vault Crypto Service Encryption User*.

### Step 8 – Prepare the environment
PPAC → Environments → env → **Enable Managed Environments** (if not already). Same region as the policy.

### Step 9 – Add environments
PPAC → **Security → Data and privacy → Customer-managed encryption key** → policy → **Edit policy → Add environments** → select → Continue → **Save** → Confirm.
1. Note the time and take a screenshot of the confirmation.
2. Straight away, capture the correlation IDs with [`Get-EnterprisePolicyActivity.ps1`](scripts/Get-EnterprisePolicyActivity.ps1):
   ```powershell
   .\scripts\Get-EnterprisePolicyActivity.ps1 -ResourceId '<policy-resource-id>' -StartTime (Get-Date).AddHours(-1) -OutDir .\evidence
   ```
3. Watch **Environment with policies → encryption status**. It can take a long time (up to four days documented).

---

## 5. Validation & testing
| # | Check | Expected |
|---|---|---|
| 1 | PPAC → Customer-managed encryption key → **Environment with policies** | Status *Enabled* / encryption complete |
| 2 | Open apps, run a flow in the environment | Works normally |
| 3 | `.\scripts\Get-EnterprisePolicy.ps1` | Policy shows its identity, key and the linked environment |
| 4 | Activity Log | The policy write **and** the identity's role assignment on the vault |
| 5 | Key Vault logs (KQL in [`cmk-checks.md`](docs/cmk-checks.md)) | `KeyWrap` / `KeyUnwrap` calls from the policy identity, ResultType Success |

```kusto
AzureDiagnostics
| where ResourceProvider == "MICROSOFT.KEYVAULT" and TimeGenerated > ago(1h)
| where OperationName in ("KeyWrap", "KeyUnwrap")
| summarize Requests = count(), Failed = countif(ResultType != "Success") by identity_claim_oid_g, OperationName
```

## 6. Troubleshooting a long-running or failed operation
**Don't retry until steps 1–4 are done.** Fill in [`templates/incident-record.md`](templates/incident-record.md) as you go.

1. **Pin down what failed:** environment name + ID (PPAC → Details), policy resource ID (JSON view), start and failure time in UTC, status text, correlation IDs.
2. **Activity Log over the whole window** (the default view misses the start of a multi-hour operation):
   ```powershell
   .\scripts\Get-EnterprisePolicyActivity.ps1 -ResourceId '<policy-resource-id>' -StartTime '2026-11-20T06:00Z' -EndTime (Get-Date) -OutDir .\evidence
   .\scripts\Get-EnterprisePolicyActivity.ps1 -ResourceId '<key-vault-resource-id>' -StartTime '2026-11-20T06:00Z' -OutDir .\evidence
   ```
   Look for `Microsoft.PowerPlatform/enterprisePolicies/write` *Failed* with `SubStatus` / `statusMessage`, role-assignment changes on the vault, and Key Vault changes (network rules, key disabled). A *Succeeded* policy write is **not** the environment encryption result.
3. **Key Vault health:** run [`Test-CmkKeyVault.ps1`](scripts/Test-CmkKeyVault.ps1) as in Step 7.
4. **Key Vault logs** (if diagnostic settings exist): 403s from the policy identity = permission or firewall; no calls at all = the service never reached the vault.
   ```kusto
   AzureDiagnostics
   | where ResourceProvider == "MICROSOFT.KEYVAULT" and TimeGenerated between (datetime(2026-11-20 06:00) .. now())
   | where OperationName in ("KeyWrap","KeyUnwrap","KeyGet","Authentication")
   | summarize count() by OperationName, ResultType, httpStatusCode_d, CallerIPAddress, bin(TimeGenerated, 30m)
   ```
5. **Power Platform side:** environment history/operations; still a Managed Environment? same region? any other operation (restore, copy, region move) running at the same time?
6. **Decide:**

   | Evidence | Action |
   |---|---|
   | Key disabled/expired, or role missing | Fix, wait 15–30 min, re-run **Add environments** |
   | Firewall blocked (403 from the service) | Enable trusted-services bypass / fix the private endpoint, re-run |
   | Nothing wrong on the Azure side | Re-run once (a failed add leaves data on the Microsoft key) |
   | Fails again | Support case with the incident record and the exported evidence |

## 7. Operations
| Task | How |
|---|---|
| Key expiry | Alert well before expiry; rotate (new key version) before it expires. Details in [`operations-and-risks.md`](docs/operations-and-risks.md) |
| Rotation | Key rotation policy (set by the build script) or manual new version; the policy follows the key |
| List policies | Resource Graph: `resources \| where type =~ "microsoft.powerplatform/enterprisepolicies"` |
| Separation of duties | Key Vault admins ≠ Power Platform admins; admins get Reader on the policy only |
| Monitoring | Key Vault diagnostic logs to Log Analytics; alert on failed `KeyUnwrap` |

## 8. Rollback
Remove the environment from the policy → it returns to the Microsoft-managed key. **The environment is disabled while this runs.** Keep the key, vault and the policy's permissions for at least **30 days** afterwards (needed for restores).

## 9. Findings & exceptions
| # | Finding | Action |
|---|---|---|
| F1 | One environment's add operation **failed after about nine hours**; the top-level result had no useful detail | Collected correlation IDs and the full Activity Log window; support case with the incident record |
| F2 | Activity Log for the policy showed only successful *Create or Update Enterprise Policy* events | A successful policy write **doesn't** prove the environment operation succeeded; that status lives in PPAC |
| F3 | The vault had several managed identities with *Key Vault Crypto Service Encryption User* (one per policy) | Map each identity to its policy; remove stale assignments only after the 30-day window |
| F4 | The first build used 2048-bit keys | Rebuilt with 3072 (`-KeySize 3072`) |
| F5 | Root cause of F1 wasn't established in the material available | Kept as an open item; section 6 lists the checks to run before retrying |

## 10. Lessons learned
1. Start with **non-prod** and record IDs before you click anything.
2. Check key **expiry** and vault **network** settings first; they are the usual reasons the service can't reach the key.
3. Don't retry blindly. Capture the evidence first, then re-run.
4. Keep Key Vault admins and Power Platform admins separate.

---

## Symptoms and error messages this guide helps with

If you searched for one of these, you're in the right place:

- **Customer-managed key (CMK) for Power Platform / Dataverse**: Enterprise policy steps.
- **Key Vault requirements for Power Platform CMK (soft delete, purge protection)**: Prerequisites.
- **Power Platform environment must be a Managed Environment for CMK**: Environment requirements.

## References
**Power Platform**
- [Manage your customer-managed encryption key](https://learn.microsoft.com/power-platform/admin/customer-managed-key)
- [Managed Environments overview](https://learn.microsoft.com/power-platform/admin/managed-environment-overview)
- [Power Platform regions and Azure regions](https://learn.microsoft.com/power-platform/admin/regions-overview)

**Azure Key Vault**
- [Key Vault soft delete and purge protection](https://learn.microsoft.com/azure/key-vault/general/soft-delete-overview)
- [Azure RBAC for Key Vault data plane (built-in roles)](https://learn.microsoft.com/azure/key-vault/general/rbac-guide)
- [Configure key auto-rotation](https://learn.microsoft.com/azure/key-vault/keys/how-to-configure-key-rotation)
- [Key Vault network security (trusted services)](https://learn.microsoft.com/azure/key-vault/general/network-security)
- [Key Vault logging](https://learn.microsoft.com/azure/key-vault/general/logging)

**Azure tooling**
- [Register a resource provider](https://learn.microsoft.com/azure/azure-resource-manager/management/resource-providers-and-types)
- [Deploy a custom template in the portal](https://learn.microsoft.com/azure/azure-resource-manager/templates/deploy-portal)
- [Azure Activity Log](https://learn.microsoft.com/azure/azure-monitor/fundamentals/activity-log)
- [Azure Resource Graph overview](https://learn.microsoft.com/azure/governance/resource-graph/overview)
