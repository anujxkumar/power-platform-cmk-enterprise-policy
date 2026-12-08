<#
.SYNOPSIS
  Activity Log for an enterprise policy (or Key Vault) over a full time window: grouped by correlation ID,
  failures highlighted, raw events exported for support.
.EXAMPLE
  .\Get-EnterprisePolicyActivity.ps1 -ResourceId '/subscriptions/<sub>/resourceGroups/rg-pp-cmk/providers/Microsoft.PowerPlatform/enterprisePolicies/ep-cmk-prod-us' -StartTime (Get-Date).AddDays(-2) -OutDir .\evidence
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $ResourceId,
    [datetime] $StartTime = (Get-Date).AddHours(-24),
    [datetime] $EndTime = (Get-Date),
    [string] $OutDir
)
# The Activity Log API returns at most 90 days; query in 24h slices so long windows aren't truncated.
$events = [System.Collections.Generic.List[object]]::new()
for ($s = $StartTime; $s -lt $EndTime; $s = $s.AddHours(24)) {
    $e = if ($s.AddHours(24) -lt $EndTime) { $s.AddHours(24) } else { $EndTime }
    Get-AzActivityLog -ResourceId $ResourceId -StartTime $s -EndTime $e -MaxRecord 1000 -WarningAction SilentlyContinue | ForEach-Object { $events.Add($_) }
}
if (-not $events.Count) { "No events for $ResourceId between $StartTime and $EndTime."; return }

$rows = $events | Sort-Object EventTimestamp | ForEach-Object {
    [pscustomobject]@{
        Time          = $_.EventTimestamp
        Operation     = $_.OperationName.LocalizedValue
        OperationId   = $_.OperationId
        Status        = $_.Status.Value
        SubStatus     = $_.SubStatus.Value
        Caller        = $_.Caller
        CorrelationId = $_.CorrelationId
        Message       = $_.Properties.Content['statusMessage']
    }
}
"== Timeline"
$rows | Format-Table Time, Operation, Status, SubStatus, Caller, CorrelationId -AutoSize

"== By correlation ID"
$rows | Group-Object CorrelationId | ForEach-Object {
    [pscustomobject]@{
        CorrelationId = $_.Name
        First         = ($_.Group | Select-Object -First 1).Time
        Last          = ($_.Group | Select-Object -Last 1).Time
        Statuses      = (($_.Group.Status | Select-Object -Unique) -join ' > ')
        Operations    = (($_.Group.Operation | Select-Object -Unique) -join '; ')
    }
} | Format-Table -AutoSize -Wrap

$failed = $rows | Where-Object Status -eq 'Failed'
if ($failed) { Write-Warning "$(@($failed).Count) failed event(s):"; $failed | Format-List Time, Operation, SubStatus, CorrelationId, Message }
else { 'No Failed events in this window. A successful policy write is not the environment encryption result; check PPAC.' }

if ($OutDir) {
    New-Item $OutDir -ItemType Directory -Force | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmm'
    $rows   | Export-Csv  (Join-Path $OutDir "activity-$stamp.csv") -NoTypeInformation
    $events | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $OutDir "activity-raw-$stamp.json")
    "Exported to $OutDir"
}
