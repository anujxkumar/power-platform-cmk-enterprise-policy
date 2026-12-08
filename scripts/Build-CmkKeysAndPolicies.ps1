# Customer-managed key (CMK) build: keys with a rotation policy, one enterprise policy per key, vault access for each
# policy identity, and Reader on each policy for the admin group.
# Run in Azure PowerShell (Connect-AzAccount) as the key custodian, who needs Key Vault Administrator on the vault
# and Owner (or User Access Administrator) on the resource groups. Safe to re-run: existing items are skipped.

param(
    [string]$SubscriptionId     = '<PROD subscription ID>',
    [string]$VaultResourceGroup = 'rg-keyvault01',
    [string]$VaultName          = 'kv-pp-cmk-01',
    [string]$PolicyResourceGroup = 'rg-policy',
    [string]$Location           = 'unitedstates',
    [int]   $KeySize            = 3072,          # the guide: use 3072 (the first build used 2048)
    [string]$AdminGroupObjectId = '<object ID of PP-Platform-Admins>',
    # enterprise policy name -> key name
    [hashtable]$Policies = @{
        'EP-AppEnv-Test'     = 'key-AppEnv-Test'
        'EP-AppEnv-Dev'      = 'key-AppEnv-Dev'
        'EP-StudentApps-Dev'   = 'key-StudentApps-Dev'
        'EP-App2-Dev'            = 'key-App2-Dev'
        'EP-App2-Test'           = 'key-App2-Test'
        'EP-App2-Prod'           = 'key-App2-Prod'
        'EP-ResearchApps-Dev'  = 'key-ResearchApps-Dev'
        'EP-ResearchApps-Test' = 'key-ResearchApps-Test'
    }
)
$ErrorActionPreference = 'Stop'
# First time only:
# Install-Module Az.Accounts, Az.KeyVault, Az.Resources -Repository PSGallery -Scope CurrentUser -Force
Connect-AzAccount
Set-AzContext -SubscriptionId $SubscriptionId | Out-Null

$VaultId = "/subscriptions/$SubscriptionId/resourceGroups/$VaultResourceGroup/providers/Microsoft.KeyVault/vaults/$VaultName"

# --- 1. Keys + rotation policy (rotate after 18 months, expire after 2 years, notify 30 days before) ---
foreach ($Key in $Policies.Values) {
    if (Get-AzKeyVaultKey -VaultName $VaultName -Name $Key -ErrorAction SilentlyContinue) {
        Write-Host "SKIP key: $Key already exists" -ForegroundColor Yellow
    } else {
        Write-Host "Creating key: $Key" -ForegroundColor Green
        Add-AzKeyVaultKey -VaultName $VaultName -Name $Key -Destination Software -KeyType RSA -Size $KeySize | Out-Null
    }
    # Both lifetime actions in ONE array (passing the parameter twice fails with
    # "Cannot bind parameter KeyRotationLifetimeAction because it is specified more than once").
    Set-AzKeyVaultKeyRotationPolicy -VaultName $VaultName -KeyName $Key -ExpiresIn (New-TimeSpan -Days 730) `
        -KeyRotationLifetimeAction @(
            @{ Action = 'Rotate'; TimeAfterCreate  = (New-TimeSpan -Days 540) },
            @{ Action = 'Notify'; TimeBeforeExpiry = (New-TimeSpan -Days 30) }
        ) | Out-Null
}

# --- 2. Enterprise policies (template file next to this script) ---------------------------------
$Template = Join-Path $PSScriptRoot 'enterprise-policy-template.json'
foreach ($PolicyName in $Policies.Keys) {
    $PolicyId = "/subscriptions/$SubscriptionId/resourceGroups/$PolicyResourceGroup/providers/Microsoft.PowerPlatform/enterprisePolicies/$PolicyName"
    if (Get-AzResource -ResourceId $PolicyId -ErrorAction SilentlyContinue) {
        Write-Host "SKIP policy: $PolicyName already exists" -ForegroundColor Yellow; continue
    }
    Write-Host "Deploying $PolicyName -> $($Policies[$PolicyName])" -ForegroundColor Green
    New-AzResourceGroupDeployment -ResourceGroupName $PolicyResourceGroup -TemplateFile $Template `
        -policyName $PolicyName -location $Location -keyVaultId $VaultId -keyName $Policies[$PolicyName] | Out-Null
}
# Redeploying with the SAME name repairs an Unhealthy policy and keeps its environments linked.

# --- 3. Vault access for each policy identity, Reader on each policy for the admin group ----------
foreach ($PolicyName in $Policies.Keys) {
    $PolicyId = "/subscriptions/$SubscriptionId/resourceGroups/$PolicyResourceGroup/providers/Microsoft.PowerPlatform/enterprisePolicies/$PolicyName"
    $PrincipalId = (Get-AzResource -ResourceId $PolicyId).Identity.PrincipalId
    if (-not (Get-AzRoleAssignment -ObjectId $PrincipalId -Scope $VaultId -RoleDefinitionName 'Key Vault Crypto Service Encryption User' -ErrorAction SilentlyContinue)) {
        Write-Host "Granting $PolicyName access to the vault" -ForegroundColor Green
        New-AzRoleAssignment -ObjectId $PrincipalId -RoleDefinitionName 'Key Vault Crypto Service Encryption User' -Scope $VaultId | Out-Null
    }
    if ($AdminGroupObjectId -notlike '<*' -and -not (Get-AzRoleAssignment -ObjectId $AdminGroupObjectId -Scope $PolicyId -RoleDefinitionName 'Reader' -ErrorAction SilentlyContinue)) {
        Write-Host "Reader on $PolicyName for the admin group" -ForegroundColor Green
        New-AzRoleAssignment -ObjectId $AdminGroupObjectId -RoleDefinitionName 'Reader' -Scope $PolicyId | Out-Null
    }
}
Write-Host 'Done. Next: Power Platform admin center > Security > Data and privacy > Customer-managed encryption key > add environments.'
