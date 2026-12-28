<#
.SYNOPSIS
    Removes public TCP port 22 from your OCI Security List once Tailscale SSH is
    verified, leaving ZERO open public TCP/UDP inbound ports.

.DESCRIPTION
    Before closing port 22, verifies live SSH connectivity over Tailscale for
    both `ubuntu` (admin) and `dev` (agent user) so you cannot lock yourself out.
    Use -Force to bypass the SSH pre-check.
    Use -ReopenMyIp as a break-glass toggle to temporarily re-allow SSH strictly
    from your current public IP if Tailscale ever breaks.

.EXAMPLE
    .\scripts\04-lockdown-public-ssh.ps1              # Verify Tailscale SSH, then close public port 22
    .\scripts\04-lockdown-public-ssh.ps1 -ReopenMyIp  # Break-glass: re-open SSH for your current IP
#>
[CmdletBinding()]
param(
    [switch]$ReopenMyIp,
    [switch]$Force,
    [string]$TailscaleHost = "oci-dev-vps",
    [string]$SecurityListOcid = "",
    [string]$Profile = "DEFAULT"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "_oci-common.ps1")

if (-not (Get-Command oci -ErrorAction SilentlyContinue)) {
    throw "OCI CLI ('oci') not found in PATH."
}

$state = Read-OciState
if ([string]::IsNullOrWhiteSpace($SecurityListOcid)) {
    $SecurityListOcid = $state["securityListOcid"]
}
if ([string]::IsNullOrWhiteSpace($SecurityListOcid)) {
    throw "SecurityListOcid not found in $(Get-OciStatePath). Pass -SecurityListOcid '<OCID>' or run 02-provision-vps.ps1 first."
}

function Test-TailscaleSsh {
    param([string]$User, [string]$HostName, [int]$TimeoutMs = 15000)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "ssh"
    $psi.Arguments = "-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new ${User}@${HostName} true"
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()

    if (-not $proc.WaitForExit($TimeoutMs)) {
        try { $proc.Kill() } catch {}
        return [PSCustomObject]@{
            Ok     = $false
            Output = "Timed out after $($TimeoutMs / 1000)s (Tailscale SSH check mode may be waiting for browser approval or host is unreachable)."
        }
    }
    $combined = ($outTask.Result + "`n" + $errTask.Result).Trim()
    return [PSCustomObject]@{
        Ok     = ($proc.ExitCode -eq 0)
        Output = $combined
    }
}

# Pre-flight verification before closing public SSH (prevents accidental lockout!)
if (-not $ReopenMyIp -and -not $Force) {
    if (-not (Get-Command ssh -ErrorAction SilentlyContinue)) {
        throw "ssh not found in PATH. Cannot verify Tailscale SSH before lockdown (or pass -Force if verified manually)."
    }
    Write-Host "[INFO] Pre-flight check: verifying Tailscale SSH access to '$TailscaleHost' before closing port 22..." -ForegroundColor Cyan
    foreach ($u in @("ubuntu", "dev")) {
        $chk = Test-TailscaleSsh -User $u -HostName $TailscaleHost
        if (-not $chk.Ok) {
            throw @"
LOCKDOWN ABORTED: Could not connect via Tailscale SSH as '${u}@${TailscaleHost}'.
Output: $($chk.Output)

Common causes:
  1. Tailscale is not running or not connected on this Windows PC or the VPS.
  2. Tailscale SSH 'check' mode requested an interactive browser re-auth — test manually first:
       ssh ${u}@${TailscaleHost}
  3. You chose a different hostname — pass -TailscaleHost '<your-hostname>'.
Once interactive Tailscale SSH works for both 'ubuntu' and 'dev', re-run this script (or pass -Force).
"@
        }
        Write-Host "[OK] Verified Tailscale SSH: ${u}@${TailscaleHost}" -ForegroundColor Green
    }
}

$ingressTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_lockdown_ingress.json"
try {
    if ($ReopenMyIp) {
        $myIp = (Invoke-RestMethod -Uri "https://api.ipify.org" -TimeoutSec 10).Trim()
        $cidr = "$myIp/32"
        Write-Host "[INFO] Break-glass: Re-opening TCP port 22 strictly for $cidr ..." -ForegroundColor Yellow
        $rules = @(
            @{
                source      = $cidr
                protocol    = "6"
                isStateless = $false
                tcpOptions  = @{ destinationPortRange = @{ min = 22; max = 22 } }
                description = "Break-glass SSH from current IP"
            },
            @{
                source      = "0.0.0.0/0"
                protocol    = "1"
                isStateless = $false
                icmpOptions = @{ type = 3; code = 4 }
                description = "Path MTU Discovery (ICMP fragmentation needed)"
            }
        )
        $ingressJson = ($rules | ConvertTo-Json -Depth 6 -Compress)
    } else {
        Write-Host "[INFO] Removing public SSH (keeping only ICMP Type 3 Code 4 for Path MTU Discovery)..." -ForegroundColor Cyan
        $rules = @(
            @{
                source      = "0.0.0.0/0"
                protocol    = "1"
                isStateless = $false
                icmpOptions = @{ type = 3; code = 4 }
                description = "Path MTU Discovery (ICMP fragmentation needed)"
            }
        )
        $ingressJson = ($rules | ConvertTo-Json -Depth 6 -Compress)
        if (-not $ingressJson.StartsWith("[")) { $ingressJson = "[$ingressJson]" }
    }

    Write-Utf8NoBom -Path $ingressTmp -Content $ingressJson
    Invoke-OciJson -Profile $Profile -Arguments @(
        "network", "security-list", "update",
        "--security-list-id", $SecurityListOcid,
        "--ingress-security-rules", "file://$ingressTmp",
        "--force"
    ) | Out-Null

    if ($ReopenMyIp) {
        Write-Host "[OK] SSH port 22 re-opened ONLY for $cidr. Close again when done!" -ForegroundColor Green
    } else {
        Write-Host "[OK] LOCKDOWN COMPLETE: ZERO public TCP/UDP inbound ports open." -ForegroundColor Green
        Write-Host "     Admin SSH : ssh ubuntu@$TailscaleHost" -ForegroundColor Green
        Write-Host "     Agent SSH : ssh dev@$TailscaleHost" -ForegroundColor Green
    }
} finally {
    Remove-Item -Path $ingressTmp -ErrorAction SilentlyContinue
}
