# CMK checks and queries

## Log Analytics: key wrap / unwrap by the policy identity (section 3.6)
```kusto
AzureDiagnostics
| where TimeGenerated > ago(1h)
| where ResourceProvider == "MICROSOFT.KEYVAULT"
| where Resource contains "kv-pp-cmk-01"
| where OperationName in ("KeyWrap", "KeyUnwrap")
| where requestUri_s contains "/keys/key-AppEnv-Test/"
| summarize Requests = count(), Successful = countif(ResultType == "Success"),
            Failed = countif(ResultType != "Success"),
            FirstSeen = min(TimeGenerated), LastSeen = max(TimeGenerated)
  by identity_claim_oid_g, OperationName
```

## Resource Graph Explorer: list the enterprise policies (section 4.2)
```kusto
resources
| where type =~ "microsoft.powerplatform/enterprisepolicies"
```

## Reader on a policy for the admin group (Azure CLI, section 5)
```bash
az account set --subscription <PROD subscription ID>
az role assignment create --assignee-object-id <group object ID> --assignee-principal-type Group \
  --role Reader \
  --scope $(az resource show -g rg-policy -n EP-Internal-Prod \
            --resource-type Microsoft.PowerPlatform/enterprisePolicies --query id -o tsv)
az role assignment list --scope <policy id> -o table
```

## Confirm an environment is on CMK (PowerShell, section 6.4)
```powershell
Add-PowerAppsAccount
$envId = "<environment ID>"
Get-AdminFlowEncryptedByMicrosoftKey -EnvironmentName $envId -ListCannotMigrateToCustomerManagedKey
Get-AdminFlowEncryptedByMicrosoftKey -EnvironmentName $envId
Get-AdminFlowEnvironmentCmkStatus   -EnvironmentName $envId
```

## Files here
| File | Use |
|---|---|
| Build-CmkKeysAndPolicies.ps1 | Keys, rotation policy, enterprise policies, vault access, Reader for the admin group |
| enterprise-policy-template.json | Template used by the script (parameters: policyName, location, keyVaultId, keyName) |
| enterprise-policy-cmk.json | Same resource as a stand-alone template for Deploy a custom template in the portal |

Never delete or disable a key, an old key version or the vault: every backup encrypted with them needs them for a restore.
