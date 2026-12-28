<#
.SYNOPSIS
    Checks month-to-date Oracle Cloud spend AND Ampere A1 cumulative usage hours
    via the OCI Usage API (UTC-safe, PowerShell 5.1 & 7+ compatible).

.EXAMPLE
    .\scripts\check-cost.ps1
#>
[CmdletBinding()]
param(
    [string]$Profile = "DEFAULT"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "_oci-common.ps1")

$ctx = Assert-OciPreflightAndHomeRegion -Profile $Profile

# Build boundaries strictly from UTC so local timezones (e.g. UTC-3 after 21:00)
# never skip day 1 of the month!
$utcNow = [DateTime]::UtcNow
$utcMonthStart = [DateTime]::new($utcNow.Year, $utcNow.Month, 1, 0, 0, 0, [DateTimeKind]::Utc)
$utcTomorrow = [DateTime]::new($utcNow.Year, $utcNow.Month, $utcNow.Day, 0, 0, 0, [DateTimeKind]::Utc).AddDays(1)
$start = $utcMonthStart.ToString("yyyy-MM-ddT00:00:00Z")
$end = $utcTomorrow.ToString("yyyy-MM-ddT00:00:00Z")

$costGroupTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_cost_groupby.json"
$usageGroupTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_usage_groupby.json"
Write-Utf8NoBom -Path $costGroupTmp -Content '["service","region"]'
Write-Utf8NoBom -Path $usageGroupTmp -Content '["skuName"]'

try {
    Write-Host "[INFO] Querying UTC month-to-date COST ($start -> $end)..." -ForegroundColor Cyan
    $costResp = Invoke-OciJson -Profile $Profile -Arguments @(
        "usage-api", "usage-summary", "request-summarized-usages",
        "--tenant-id", $ctx.TenancyOcid,
        "--time-usage-started", $start,
        "--time-usage-ended", $end,
        "--granularity", "MONTHLY",
        "--query-type", "COST",
        "--group-by", "file://$costGroupTmp"
    )

    $costItems = @()
    if ($costResp -and $costResp.data -and $costResp.data.PSObject.Properties["items"] -and $costResp.data.items) {
        $costItems = @($costResp.data.items)
    }

    $total = 0.0
    if ($costItems.Count -eq 0) {
        Write-Host "[OK] No billable cost items returned for this UTC month (0.00)." -ForegroundColor Green
    } else {
        $rows = foreach ($item in $costItems) {
            $amt = if ($null -ne $item."computed-amount") { [double]$item."computed-amount" } else { 0.0 }
            $total += $amt
            [PSCustomObject]@{
                Service  = $item.service
                Region   = $item.region
                Amount   = [math]::Round($amt, 4)
                Currency = $item.currency
            }
        }
        $rows | Format-Table -AutoSize
        if ($total -gt 0) {
            Write-Warning "NON-ZERO SPEND DETECTED: Total = $([math]::Round($total, 4)). Open OCI Console -> Cost Analysis grouped by SKU immediately!"
        } else {
            Write-Host "[OK] Total computed spend this UTC month: 0.00" -ForegroundColor Green
        }
    }

    # Also query cumulative USAGE hours for Ampere A1 so you can track proximity to 1,500 OCPU-h / 9,000 GB-h
    Write-Host ""
    Write-Host "[INFO] Querying UTC month-to-date Ampere A1 USAGE hours..." -ForegroundColor Cyan
    $usageResp = Invoke-OciJson -Profile $Profile -Arguments @(
        "usage-api", "usage-summary", "request-summarized-usages",
        "--tenant-id", $ctx.TenancyOcid,
        "--time-usage-started", $start,
        "--time-usage-ended", $end,
        "--granularity", "MONTHLY",
        "--query-type", "USAGE",
        "--group-by", "file://$usageGroupTmp"
    )

    $usageItems = @()
    if ($usageResp -and $usageResp.data -and $usageResp.data.PSObject.Properties["items"] -and $usageResp.data.items) {
        $usageItems = @($usageResp.data.items | Where-Object { $_.PSObject.Properties["sku-name"] -and $_."sku-name" -match "A1" })
    }

    if ($usageItems.Count -eq 0) {
        Write-Host "[INFO] No Ampere A1 usage recorded yet for this UTC month (billing data lags a few hours)." -ForegroundColor DarkGray
    } else {
        $uRows = foreach ($u in $usageItems) {
            $qty = if ($null -ne $u."computed-quantity") { [double]$u."computed-quantity" } else { 0.0 }
            $unit = if ($u.PSObject.Properties["unit"] -and $u.unit) { $u.unit } else { "hours" }
            $capNote = if ($u."sku-name" -match "OCPU") {
                "Free pools: 1,500 (All) / 3,000 (PAYG Price List)"
            } elseif ($u."sku-name" -match "Memory") {
                "Free pools: 9,000 (All) / 18,000 (PAYG Price List)"
            } else { "" }
            [PSCustomObject]@{
                SKU       = $u."sku-name"
                Quantity  = [math]::Round($qty, 2)
                Unit      = $unit
                Reference = $capNote
            }
        }
        $uRows | Format-Table -AutoSize
    }
} finally {
    Remove-Item -Path $costGroupTmp, $usageGroupTmp -ErrorAction SilentlyContinue
}
