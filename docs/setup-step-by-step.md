# Setup step by step

Based on Microsoft's documented process ("Manage your customer-managed encryption key"). Check that page for changes before you start.

## 1. Subscription and resource provider (once per subscription)
Azure portal → **Subscriptions** → sub → **Resource providers** → `Microsoft.PowerPlatform` → **Register**.
~~~powershell
Register-AzResourceProvider -ProviderNamespace Microsoft.PowerPlatform
~~~

## 2. Resource group and Key Vault
- Resource group in an Azure region inside the Power Platform region (e.g. Central US for *United States*).
- Key Vault with **soft delete** and **purge protection** on; permission model **Azure RBAC**.
~~~powershell
New-AzKeyVault -Name kv-pp-cmk-01 -ResourceGroupName rg-pp-cmk -Location centralus -EnablePurgeProtection -EnableRbacAuthorization
~~~
Private endpoint / disabled public access is supported: also tick **Allow trusted Microsoft services to bypass this firewall**.

## 3. Key
Keys → **Generate/Import** → Generate · RSA · **2048 or 3072**. If you set an expiry date, create an alert well before it (an expired key disables every environment using it).
~~~powershell
Add-AzKeyVaultKey -VaultName kv-pp-cmk-01 -Name pp-cmk-key -Destination Software -KeyType RSA -Size 3072
~~~
HSM-protected keys and Managed HSM are supported; see the Microsoft page for those paths.

## 4. Enterprise policy
Microsoft provides a JSON template for the policy (Azure portal → **Deploy a custom template**). You fill in:
- policy name, Power Platform **location** (e.g. `unitedstates`),
- **keyVaultId** (vault → Overview → JSON view → Resource ID),
- **keyName**.
The policy gets a **system-assigned managed identity**.

## 5. Give the policy access to the key
Key Vault → **Access control (IAM)** → Add role assignment → **Key Vault Crypto Service Encryption User** → member = the enterprise policy → Review + assign.
(Access-policy vaults: Get on keys; Wrap Key and Unwrap Key.)

## 6. Let Power Platform admins see the policy
Enterprise policy resource → **Access control (IAM)** → **Reader** for the Power Platform admins (group).

## 7. Prepare the environment
PPAC → Environments → env → **Enable Managed Environments** (if not already). Same region as the policy.

## 8. Add the environment
PPAC → **Security** → **Data and privacy** → **Customer-managed encryption key** → policy → **Edit policy** → **Add environments** → select → Continue → **Save** → Confirm.
- Note the time and keep the browser session's details (screenshot of the confirmation).
- Run [`Get-EnterprisePolicyActivity.ps1`](../scripts/Get-EnterprisePolicyActivity.ps1) right after, to capture the correlation IDs.

## 9. Check status
**Environment with policies** tab → encryption status. It can take a long time (Microsoft documents up to four days).
