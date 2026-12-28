<#
.SYNOPSIS
    Applies aggressive zero-cost guardrails to an Oracle Cloud (OCI) Pay As You Go
    tenancy BEFORE provisioning any compute resources.

.DESCRIPTION
    1. Verifies your OCI CLI profile targets your tenancy's Home Region.
    2. Creates (or reuses) a dedicated 'dev-vps' compartment.
    3. Applies tenancy-wide Compartment Quotas that zero out major paid families
       globally (compute, memory, block storage, database, load-balancer,
       filesystem, container-engine, and reserved public IPs), whitelisting ONLY
       Ampere A1 (VM.Standard.A1.Flex), <= 200 GB block storage, and <= 5 volume
       backups strictly inside your Home Region.
    4. Creates a tenancy-wide $1/month Budget with 1% ACTUAL ($0.01) and 100%
       FORECAST ($1.00) email alert rules (updating recipients if -AlertEmail changed).

    Defaults to 2 OCPUs / 12 GB RAM (guaranteed $0 under ALL Oracle Always Free
    documentation). Pass -MaxOcpus 4 -MaxMemoryGB 24 ONLY if you explicitly opt
    into testing the PAYG 3,000 OCPU-h / 18,000 GB-h Price List allowance.

.EXAMPLE
    .\scripts\01-setup-cost-guardrails.ps1 -AlertEmail "you@example.com"
    .\scripts\01-setup-cost-guardrails.ps1 -AlertEmail "you@example.com" -MaxOcpus 4 -MaxMemoryGB 24
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[^@\s]+@[^@\s]+\.[^@\s]+$')]
    [string]$AlertEmail,

    [string]$CompartmentName = "dev-vps",

    [ValidateRange(1, 4)]
    [int]$MaxOcpus = 2,

    [ValidateRange(6, 24)]
    [int]$MaxMemoryGB = 12,

    [ValidateRange(50, 200)]
    [int]$MaxStorageGB = 200,

    [ValidateRange(1, 100)]
    [int]$BudgetAmount = 1,

    [string]$Profile = "DEFAULT"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "_oci-common.ps1")

# --- 1. Pre-flight & Home Region Verification ---
$ctx = Assert-OciPreflightAndHomeRegion -Profile $Profile
$tenancyOcid = $ctx.TenancyOcid
$homeRegion = $ctx.HomeRegion
Write-Host "[OK] Tenancy: $tenancyOcid" -ForegroundColor Green
Write-Host "[OK] Home Region verified: $homeRegion" -ForegroundColor Green

# --- 2. Create or Reuse Dedicated Compartment ---
$compList = Invoke-OciJson -Profile $Profile -Arguments @(
    "iam", "compartment", "list",
    "--compartment-id", $tenancyOcid,
    "--name", $CompartmentName,
    "--lifecycle-state", "ACTIVE"
)
$comp = if ($compList -and $compList.data) { @($compList.data) | Select-Object -First 1 } else { $null }
if (-not $comp) {
    Write-Host "[INFO] Creating compartment '$CompartmentName'..." -ForegroundColor Cyan
    $comp = (Invoke-OciJson -Profile $Profile -Arguments @(
        "iam", "compartment", "create",
        "--compartment-id", $tenancyOcid,
        "--name", $CompartmentName,
        "--description", "Isolated compartment for Always Free T3 Code Dev VPS",
        "--wait-for-state", "ACTIVE"
    )).data
    Start-Sleep -Seconds 5
}
$compartmentOcid = $comp.id
Write-Host "[OK] Compartment '$CompartmentName': $compartmentOcid" -ForegroundColor Green

# --- 3. Apply Tenancy-Wide Compartment Quotas (Hard Resource Prevention) ---
$quotaName = "AlwaysFree-ZeroCost-Guardrail"
$quotaStatements = @(
    "zero compute-core quotas in tenancy",
    "set compute-core quota standard-a1-core-count to $MaxOcpus in tenancy where request.region = $homeRegion",
    "set compute-core quota standard-a1-core-regional-count to $MaxOcpus in tenancy where request.region = $homeRegion",
    "zero compute-memory quotas in tenancy",
    "set compute-memory quota standard-a1-memory-count to $MaxMemoryGB in tenancy where request.region = $homeRegion",
    "set compute-memory quota standard-a1-memory-regional-count to $MaxMemoryGB in tenancy where request.region = $homeRegion",
    "zero block-storage quotas in tenancy",
    "set block-storage quota total-storage-gb to $MaxStorageGB in tenancy where request.region = $homeRegion",
    "set block-storage quota backup-count to 5 in tenancy where request.region = $homeRegion",
    "zero database quotas in tenancy",
    "zero load-balancer quotas in tenancy",
    "zero filesystem quotas in tenancy",
    "zero container-engine quotas in tenancy",
    "set vcn quota reserved-public-ip-count to 0 in tenancy"
)

$statementsTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_quota_statements.json"
Write-Utf8NoBom -Path $statementsTmp -Content ($quotaStatements | ConvertTo-Json -Compress)

try {
    $existingQuotas = Invoke-OciJson -Profile $Profile -Arguments @(
        "limits", "quota", "list",
        "--compartment-id", $tenancyOcid,
        "--name", $quotaName,
        "--lifecycle-state", "ACTIVE"
    )
    $existingQuota = if ($existingQuotas -and $existingQuotas.data) { @($existingQuotas.data) | Select-Object -First 1 } else { $null }
    $quotaDesc = "Guardrail: <=$MaxOcpus A1 OCPUs, <=$MaxMemoryGB GB RAM, <=$MaxStorageGB GB storage, <=5 backups in $homeRegion"

    if ($existingQuota) {
        Write-Host "[INFO] Updating existing Compartment Quota '$quotaName' ($($existingQuota.id))..." -ForegroundColor Cyan
        $quota = (Invoke-OciJson -Profile $Profile -Arguments @(
            "limits", "quota", "update",
            "--quota-id", $existingQuota.id,
            "--description", $quotaDesc,
            "--statements", "file://$statementsTmp",
            "--force"
        )).data
    } else {
        Write-Host "[INFO] Creating Compartment Quota '$quotaName'..." -ForegroundColor Cyan
        $quota = (Invoke-OciJson -Profile $Profile -Arguments @(
            "limits", "quota", "create",
            "--compartment-id", $tenancyOcid,
            "--name", $quotaName,
            "--description", $quotaDesc,
            "--statements", "file://$statementsTmp"
        )).data
    }
    $quotaOcid = $quota.id
    Write-Host "[OK] Hard Compartment Quotas applied: $quotaOcid" -ForegroundColor Green
} finally {
    Remove-Item -Path $statementsTmp -ErrorAction SilentlyContinue
}

# --- 4. Create Tenancy-Wide Monthly Budget + Alert Rules ---
$budgetCmds = Get-OciBudgetCommandPaths -Profile $Profile
$budgetName = "AlwaysFree-ZeroCost-Budget"

$existingBudgets = Invoke-OciJson -Profile $Profile -Arguments ($budgetCmds.BudgetCmd + @(
    "list",
    "--compartment-id", $tenancyOcid,
    "--display-name", $budgetName,
    "--lifecycle-state", "ACTIVE"
))
$budget = if ($existingBudgets -and $existingBudgets.data) { @($existingBudgets.data) | Select-Object -First 1 } else { $null }

if (-not $budget) {
    Write-Host "[INFO] Creating monthly budget '$budgetName' (amount = $BudgetAmount)..." -ForegroundColor Cyan
    $targetsTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_budget_targets.json"
    Write-Utf8NoBom -Path $targetsTmp -Content "[`"$tenancyOcid`"]"
    try {
        $budget = (Invoke-OciJson -Profile $Profile -Arguments ($budgetCmds.BudgetCmd + @(
            "create",
            "--compartment-id", $tenancyOcid,
            "--amount", "$BudgetAmount",
            "--reset-period", "MONTHLY",
            "--display-name", $budgetName,
            "--description", "Zero-cost tripwire for Always Free PAYG tenancy",
            "--target-type", "COMPARTMENT",
            "--targets", "file://$targetsTmp"
        ))).data
    } finally {
        Remove-Item -Path $targetsTmp -ErrorAction SilentlyContinue
    }
}
$budgetOcid = $budget.id
Write-Host "[OK] Budget '$budgetName': $budgetOcid" -ForegroundColor Green

$existingAlertsResp = Invoke-OciJson -Profile $Profile -Arguments ($budgetCmds.AlertRuleCmd + @("list", "--budget-id", $budgetOcid))
$existingAlerts = @()
if ($existingAlertsResp -and $existingAlertsResp.data) {
    $existingAlerts = @($existingAlertsResp.data)
}

$desiredRules = @(
    @{
        Name      = "ZeroCost-Actual-1pct"
        Type      = "ACTUAL"
        Threshold = "1"
        Message   = "ALERT: Your Oracle Cloud tenancy incurred non-zero spend (>=1% of $BudgetAmount). Open Cost Analysis grouped by SKU and Region immediately!"
    },
    @{
        Name      = "ZeroCost-Forecast-100pct"
        Type      = "FORECAST"
        Threshold = "100"
        Message   = "WARNING: Oracle Cloud forecasts monthly spend reaching $BudgetAmount. Open Cost Analysis grouped by SKU and Region to inspect active resources!"
    }
)

foreach ($rule in $desiredRules) {
    $existing = $existingAlerts | Where-Object { $_."display-name" -eq $rule.Name -and $_."lifecycle-state" -eq "ACTIVE" } | Select-Object -First 1
    if (-not $existing) {
        Write-Host "[INFO] Creating $($rule.Type) alert rule '$($rule.Name)' -> $AlertEmail..." -ForegroundColor Cyan
        Invoke-OciJson -Profile $Profile -Arguments ($budgetCmds.AlertRuleCmd + @(
            "create",
            "--budget-id", $budgetOcid,
            "--display-name", $rule.Name,
            "--type", $rule.Type,
            "--threshold", $rule.Threshold,
            "--threshold-type", "PERCENTAGE",
            "--recipients", $AlertEmail,
            "--message", $rule.Message
        )) | Out-Null
        Write-Host "[OK] Created '$($rule.Name)'." -ForegroundColor Green
    } elseif ($existing.recipients -ne $AlertEmail) {
        Write-Host "[INFO] Updating recipient on '$($rule.Name)' to $AlertEmail..." -ForegroundColor Cyan
        Invoke-OciJson -Profile $Profile -Arguments ($budgetCmds.AlertRuleCmd + @(
            "update",
            "--budget-id", $budgetOcid,
            "--alert-rule-id", $existing.id,
            "--recipients", $AlertEmail
        )) | Out-Null
        Write-Host "[OK] Updated recipient on '$($rule.Name)'." -ForegroundColor Green
    } else {
        Write-Host "[OK] Alert rule '$($rule.Name)' already active for $AlertEmail." -ForegroundColor Green
    }
}

# --- 5. Persist Local State (outside git repo at ~/.oci-dev-vps/state.json) ---
$state = Read-OciState
$state["tenancyOcid"] = $tenancyOcid
$state["region"] = $homeRegion
$state["compartmentName"] = $CompartmentName
$state["compartmentOcid"] = $compartmentOcid
$state["quotaOcid"] = $quotaOcid
$state["quotaName"] = $quotaName
$state["budgetOcid"] = $budgetOcid
$state["budgetName"] = $budgetName
$state["alertEmail"] = $AlertEmail
$state["maxOcpus"] = $MaxOcpus
$state["maxMemoryGB"] = $MaxMemoryGB
$state["maxStorageGB"] = $MaxStorageGB
$statePath = Save-OciState -State $state

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " COST GUARDRAILS ACTIVE!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host "Home Region   : $homeRegion"
Write-Host "Compartment   : $CompartmentName ($compartmentOcid)"
Write-Host "Hard Caps     : <=$MaxOcpus A1 OCPUs, <=$MaxMemoryGB GB RAM, <=$MaxStorageGB GB Storage, <=5 Backups (in $homeRegion ONLY)"
Write-Host "Zeroed Out    : Non-A1 compute, other regions (for listed families), databases, load balancers, file storage, OKE, reserved public IPs"
Write-Host "Budget Alerts : $AlertEmail (evaluated daily; triggers at 1% actual and 100% forecast of $BudgetAmount)"
Write-Host "State Saved   : $statePath"
Write-Host "Note          : OCI quota changes can take 1-2 minutes to propagate before launching a VM." -ForegroundColor DarkGray
Write-Host ""
Write-Host "Next step: Run .\scripts\02-provision-vps.ps1" -ForegroundColor Cyan
