<#
.SYNOPSIS
  Check a Key Vault + key against Power Platform CMK requirements and show crypto role holders.
.NOTES
  Az.KeyVault, Az.Resources. Needs Reader on the vault and Key Vault Reader (data plane) to read key properties.
.EXAMPLE
  .\Test-CmkKeyVault.ps1 -VaultName kv-pp-cmk-01 -KeyName pp-cmk-key -PolicyName ep-cmk-prod-us -PolicyResourceGroup rg-pp-cmk
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $VaultName,
    [Parameter(Mandatory)] [string] $KeyName,
    [string] $PolicyName,
    [string] $PolicyResourceGroup,
    [int] $WarnDays = 90
)
$r = [System.Collections.Generic.List[object]]::new()
function Add($c, $ok, $v, $n = '') { $r.Add([pscustomobject]@{ Check = $c; Result = if ($ok) { 'PASS' } else { 'FAIL' }; Value = $v; Note = $n }) }

$kv = Get-AzKeyVault -VaultName $VaultName
if (-not $kv) { throw "Vault $VaultName not found (check Get-AzKeyVault -InRemovedState)." }
Add 'Soft delete'      ([bool]$kv.EnableSoftDelete)     $kv.EnableSoftDelete     'Required'
Add 'Purge protection' ([bool]$kv.EnablePurgeProtection) $kv.EnablePurgeProtection 'Required'
Add 'RBAC permission model' ([bool]$kv.EnableRbacAuthorization) $kv.EnableRbacAuthorization 'Recommended (access policies also work)'
$pna = $kv.PublicNetworkAccess
$bypass = $kv.NetworkAcls.Bypass
$def = $kv.NetworkAcls.DefaultAction
Add 'Network' (($def -ne 'Deny') -or ($bypass -match 'AzureServices')) "public=$pna default=$def bypass=$bypass" 'If restricted, AzureServices bypass must be on'

$key = Get-AzKeyVaultKey -VaultName $VaultName -Name $KeyName
if ($key) {
    $k = $key.Key
    Add 'Key enabled' ([bool]$key.Enabled) $key.Enabled
    Add 'Key type/size' (($key.KeyType -match 'RSA') -and ($k.N.Length * 8 -in 2048, 3072)) "$($key.KeyType) $($k.N.Length * 8)" 'RSA / RSA-HSM 2048 or 3072'
    $exp = $key.Expires
    Add 'Key expiry' ((-not $exp) -or ($exp -gt (Get-Date).AddDays($WarnDays))) $(if ($exp) { $exp } else { 'none' }) "Fails if within $WarnDays days"
    Add 'Key version' $true $key.Version 'Compare with the version in the enterprise policy'
} else { Add 'Key exists' $false $KeyName }

$roles = Get-AzRoleAssignment -Scope $kv.ResourceId | Where-Object RoleDefinitionName -match 'Crypto|Key Vault Administrator'
$roles | ForEach-Object { Add "Role: $($_.RoleDefinitionName)" $true $_.DisplayName $_.ObjectType }

if ($PolicyName) {
    $p = Get-AzResource -ResourceType 'Microsoft.PowerPlatform/enterprisePolicies' -Name $PolicyName -ResourceGroupName $PolicyResourceGroup -ExpandProperties
    $policyPrincipal = $p.Identity.PrincipalId
    $has = $roles | Where-Object { $_.ObjectId -eq $policyPrincipal -and $_.RoleDefinitionName -eq 'Key Vault Crypto Service Encryption User' }
    Add 'Policy identity has crypto role' ([bool]$has) $policyPrincipal 'Key Vault Crypto Service Encryption User on the vault (or key)'
    $pk = $p.Properties.encryption.keyVault
    if ($pk) { Add 'Policy points at this vault/key' (($pk.id -eq $kv.ResourceId) -and ($pk.key.name -eq $KeyName)) "$($pk.key.name) $($pk.key.version)" }
}
$r | Format-Table -AutoSize -Wrap
