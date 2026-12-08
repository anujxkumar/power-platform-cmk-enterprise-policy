<#
.SYNOPSIS
  List Power Platform enterprise policies in the current subscription with identity, key vault/key and location.
.EXAMPLE
  .\Get-EnterprisePolicy.ps1 | Format-Table
#>
Get-AzResource -ResourceType 'Microsoft.PowerPlatform/enterprisePolicies' -ExpandProperties | ForEach-Object {
    $kvp = $_.Properties.encryption.keyVault
    [pscustomobject]@{
        Name        = $_.Name
        Kind        = $_.Kind
        Location    = $_.Location
        Group       = $_.ResourceGroupName
        PrincipalId = $_.Identity.PrincipalId
        KeyVault    = if ($kvp) { ($kvp.id -split '/')[-1] } else { $null }
        Key         = if ($kvp) { "$($kvp.key.name) $($kvp.key.version)" } else { $null }
        State       = $_.Properties.encryption.state
        ResourceId  = $_.ResourceId
    }
}
