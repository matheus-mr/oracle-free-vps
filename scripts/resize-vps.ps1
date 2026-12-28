<#
.SYNOPSIS
    Safely resizes your OCI Ampere A1 VPS (VM.Standard.A1.Flex) without fragile
    inline PowerShell JSON quoting.

.DESCRIPTION
    Uses a UTF-8-no-BOM temp JSON file for --shape-config so it works reliably on
    Windows PowerShell 5.1 and PowerShell 7+.
    Note: Resizing requires a brief VM reboot (~1-2 minutes).
    If scaling UP (e.g., 2/12 -> 4/24), update your Compartment Quota first with:
      .\scripts\01-setup-cost-guardrails.ps1 -AlertEmail "you@example.com" -MaxOcpus 4 -MaxMemoryGB 24

.EXAMPLE
    .\scripts\resize-vps.ps1 -Ocpus 2 -MemoryGB 12
    .\scripts\resize-vps.ps1 -Ocpus 4 -MemoryGB 24
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateRange(1, 4)]
    [int]$Ocpus,

    [Parameter(Mandatory = $true)]
    [ValidateRange(6, 24)]
    [int]$MemoryGB,

    [string]$InstanceOcid = "",
    [string]$Profile = "DEFAULT"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "_oci-common.ps1")

$state = Read-OciState
if ([string]::IsNullOrWhiteSpace($InstanceOcid)) {
    $InstanceOcid = $state["instanceOcid"]
}
if ([string]::IsNullOrWhiteSpace($InstanceOcid)) {
    throw "InstanceOcid not found in $(Get-OciStatePath). Pass -InstanceOcid '<OCID>'."
}

$shapeTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_resize_shape.json"
Write-Utf8NoBom -Path $shapeTmp -Content "{`"ocpus`":$Ocpus,`"memoryInGBs`":$MemoryGB}"

try {
    Write-Host "[INFO] Resizing instance $InstanceOcid to $Ocpus OCPU / $MemoryGB GB RAM (triggers brief reboot)..." -ForegroundColor Cyan
    Invoke-OciJson -Profile $Profile -Arguments @(
        "compute", "instance", "update",
        "--instance-id", $InstanceOcid,
        "--shape-config", "file://$shapeTmp",
        "--force"
    ) | Out-Null

    $state["ocpus"] = $Ocpus
    $state["memoryGB"] = $MemoryGB
    Save-OciState -State $state | Out-Null

    Write-Host "[OK] Resize requested ($Ocpus OCPU / $MemoryGB GB RAM). Wait ~1-2 minutes for the VM to come back online." -ForegroundColor Green
} finally {
    Remove-Item -Path $shapeTmp -ErrorAction SilentlyContinue
}
