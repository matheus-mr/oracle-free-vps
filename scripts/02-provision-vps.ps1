<#
.SYNOPSIS
    Idempotently provisions networking and an Oracle Cloud Always Free ARM64 VPS
    (VM.Standard.A1.Flex, Ubuntu 24.04 Minimal aarch64) in your Home Region, with
    a safe retry loop for "Out of host capacity" errors.

.DESCRIPTION
    Refuses to launch unless scripts\01-setup-cost-guardrails.ps1 has successfully
    created your active Compartment Quota, Monthly Budget, and both Alert Rules.

    Defaults to 2 OCPUs / 12 GB RAM (1,488 OCPU-h / 8,928 GB-h in a 31-day month,
    staying under the 1,500 / 9,000 pool). Pass -Ocpus 4 -MemoryGB 24 after
    updating quotas only if you opt into the month-long PAYG 4/24 probe
    (see docs\02-zero-cost-guardrails.md).

.EXAMPLE
    .\scripts\02-provision-vps.ps1
    .\scripts\02-provision-vps.ps1 -Ocpus 4 -MemoryGB 24 -BootVolumeGB 150
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 4)]
    [int]$Ocpus = 2,

    [ValidateRange(6, 24)]
    [int]$MemoryGB = 12,

    [ValidateRange(50, 200)]
    [int]$BootVolumeGB = 150,

    [string]$DisplayName = "oci-dev-vps",

    [string]$CompartmentName = "dev-vps",

    [string]$SshKeyPath = (Join-Path $HOME ".ssh\oci_vps_ed25519"),

    [string]$SshSourceCidr = "",

    [switch]$AllowAnySshIp,

    [switch]$UpdateSshIp,

    [switch]$StartIfStopped,

    [ValidateRange(30, 3600)]
    [int]$RetryIntervalSeconds = 90,

    [ValidateRange(0, 10000)]
    [int]$MaxRetries = 200,

    [string]$Profile = "DEFAULT"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "_oci-common.ps1")

function Build-BootstrapIngressJson {
    param([string]$SshCidr)
    $rules = @(
        @{
            source      = $SshCidr
            protocol    = "6"
            isStateless = $false
            tcpOptions  = @{ destinationPortRange = @{ min = 22; max = 22 } }
            description = "Temporary bootstrap SSH - close after Tailscale setup"
        },
        @{
            source      = "0.0.0.0/0"
            protocol    = "1"
            isStateless = $false
            icmpOptions = @{ type = 3; code = 4 }
            description = "Path MTU Discovery (ICMP fragmentation needed)"
        }
    )
    return ($rules | ConvertTo-Json -Depth 6 -Compress)
}

function Wait-TcpPort {
    param([string]$HostIp, [int]$Port = 22, [int]$TimeoutSeconds = 180)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    Write-Host "[INFO] Waiting for SSH (TCP $Port) on $HostIp to accept connections..." -ForegroundColor Cyan
    while ((Get-Date) -lt $deadline) {
        $client = New-Object System.Net.Sockets.TcpClient
        try {
            $async = $client.BeginConnect($HostIp, $Port, $null, $null)
            if ($async.AsyncWaitHandle.WaitOne(3000, $false) -and $client.Connected) {
                $client.EndConnect($async)
                Write-Host "[OK] TCP port $Port is reachable on $HostIp." -ForegroundColor Green
                return $true
            }
        } catch {
            # Not ready yet
        } finally {
            $client.Close()
        }
        Start-Sleep -Seconds 5
    }
    Write-Warning "TCP port $Port did not answer within ${TimeoutSeconds}s (VM may still be finishing first-boot cloud-init or your IP changed)."
    return $false
}

# --- 1. Pre-flight, Home Region & Mandatory Cost Guardrail Verification ---
if (-not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
    throw "OpenSSH ('ssh-keygen') not found in PATH."
}

$ctx = Assert-OciPreflightAndHomeRegion -Profile $Profile
$tenancyOcid = $ctx.TenancyOcid
$configRegion = $ctx.HomeRegion
Write-Host "[OK] Verified Home Region: $configRegion" -ForegroundColor Green

# Refuse to launch unless Quota + Budget + both Alert Rules exist and are ACTIVE
Write-Host "[INFO] Verifying active zero-cost guardrails (Quota + Budget + Alert Rules)..." -ForegroundColor Cyan
$quotaList = Invoke-OciJson -Profile $Profile -Arguments @(
    "limits", "quota", "list",
    "--compartment-id", $tenancyOcid,
    "--name", "AlwaysFree-ZeroCost-Guardrail",
    "--lifecycle-state", "ACTIVE"
)
if (-not $quotaList -or -not $quotaList.data -or @($quotaList.data).Count -eq 0) {
    throw "SAFETY STOP: Active quota 'AlwaysFree-ZeroCost-Guardrail' not found. Run .\scripts\01-setup-cost-guardrails.ps1 FIRST!"
}

$budgetCmds = Get-OciBudgetCommandPaths -Profile $Profile
$budgetList = Invoke-OciJson -Profile $Profile -Arguments ($budgetCmds.BudgetCmd + @(
    "list",
    "--compartment-id", $tenancyOcid,
    "--display-name", "AlwaysFree-ZeroCost-Budget",
    "--lifecycle-state", "ACTIVE"
))
if (-not $budgetList -or -not $budgetList.data -or @($budgetList.data).Count -eq 0) {
    throw "SAFETY STOP: Active budget 'AlwaysFree-ZeroCost-Budget' not found. Run .\scripts\01-setup-cost-guardrails.ps1 FIRST!"
}
$activeBudgetId = $budgetList.data[0].id
$alertList = Invoke-OciJson -Profile $Profile -Arguments ($budgetCmds.AlertRuleCmd + @("list", "--budget-id", $activeBudgetId))
$activeAlertNames = @()
if ($alertList -and $alertList.data) {
    $activeAlertNames = @($alertList.data | Where-Object { $_."lifecycle-state" -eq "ACTIVE" } | ForEach-Object { $_."display-name" })
}
if (("ZeroCost-Actual-1pct" -notin $activeAlertNames) -or ("ZeroCost-Forecast-100pct" -notin $activeAlertNames)) {
    throw "SAFETY STOP: Required budget alert rules ('ZeroCost-Actual-1pct' and 'ZeroCost-Forecast-100pct') are missing. Re-run .\scripts\01-setup-cost-guardrails.ps1 FIRST!"
}
Write-Host "[OK] Guardrails verified: Quota + Budget + both Alert Rules are ACTIVE." -ForegroundColor Green

$state = Read-OciState
$compartmentOcid = $state["compartmentOcid"]
if (-not $compartmentOcid) {
    $compResp = Invoke-OciJson -Profile $Profile -Arguments @(
        "iam", "compartment", "list",
        "--compartment-id", $tenancyOcid,
        "--name", $CompartmentName,
        "--lifecycle-state", "ACTIVE"
    )
    if ($compResp -and $compResp.data -and @($compResp.data).Count -gt 0) {
        $compartmentOcid = @($compResp.data)[0].id
    } else {
        throw "Compartment '$CompartmentName' not found. Run .\scripts\01-setup-cost-guardrails.ps1 FIRST!"
    }
}
$state["tenancyOcid"] = $tenancyOcid
$state["region"] = $configRegion
$state["compartmentOcid"] = $compartmentOcid
$state["compartmentName"] = $CompartmentName
Write-Host "[OK] Using compartment '$CompartmentName': $compartmentOcid" -ForegroundColor Green

# --- 2. SSH Keypair (Cross-compatible PowerShell 5.1 & 7.3+) ---
$sshDir = Split-Path -Path $SshKeyPath -Parent
if (-not (Test-Path $sshDir)) {
    New-Item -ItemType Directory -Path $sshDir -Force | Out-Null
}
$sshPubPath = "$SshKeyPath.pub"
if (-not (Test-Path $SshKeyPath) -or -not (Test-Path $sshPubPath)) {
    Write-Host "[INFO] Generating Ed25519 SSH keypair at $SshKeyPath ..." -ForegroundColor Cyan
    $emptyPassphraseArg = if ($PSVersionTable.PSVersion.Major -ge 7) { "" } else { '""' }
    & ssh-keygen -t ed25519 -f $SshKeyPath -N $emptyPassphraseArg -C "oci-dev-vps"
    if ($LASTEXITCODE -ne 0) { throw "ssh-keygen failed." }
} else {
    Write-Host "[OK] Reusing existing SSH keypair: $SshKeyPath" -ForegroundColor Green
}

# --- 3. Determine Temporary SSH Source CIDR ---
if ($AllowAnySshIp) {
    $SshSourceCidr = "0.0.0.0/0"
    Write-Warning "Temporary SSH port 22 will be open to 0.0.0.0/0. Run 04-lockdown-public-ssh.ps1 as soon as Tailscale is connected!"
} elseif ([string]::IsNullOrWhiteSpace($SshSourceCidr)) {
    try {
        $myIp = (Invoke-RestMethod -Uri "https://api.ipify.org" -TimeoutSec 10).Trim()
        $SshSourceCidr = "$myIp/32"
        Write-Host "[OK] Detected current public IP for temporary SSH: $SshSourceCidr" -ForegroundColor Green
    } catch {
        throw "Could not auto-detect your public IP via api.ipify.org. Pass -SshSourceCidr '<YOUR_IP>/32' explicitly."
    }
}

# --- 4. Idempotent Networking (VCN, IGW, Route Table, Security List, Subnet) ---
$vcnList = Invoke-OciJson -Profile $Profile -Arguments @("network", "vcn", "list", "--compartment-id", $compartmentOcid, "--display-name", "dev-vps-vcn")
$vcn = if ($vcnList -and $vcnList.data) { $vcnList.data | Where-Object { $_."lifecycle-state" -eq "AVAILABLE" } | Select-Object -First 1 } else { $null }
if (-not $vcn) {
    Write-Host "[INFO] Creating VCN 'dev-vps-vcn' (10.0.0.0/16)..." -ForegroundColor Cyan
    $vcn = (Invoke-OciJson -Profile $Profile -Arguments @(
        "network", "vcn", "create",
        "--compartment-id", $compartmentOcid,
        "--cidr-block", "10.0.0.0/16",
        "--display-name", "dev-vps-vcn",
        "--dns-label", "devvpsvcn",
        "--wait-for-state", "AVAILABLE"
    )).data
}
$vcnOcid = $vcn.id
$state["vcnOcid"] = $vcnOcid
Write-Host "[OK] VCN: $vcnOcid" -ForegroundColor Green

$igwList = Invoke-OciJson -Profile $Profile -Arguments @("network", "internet-gateway", "list", "--compartment-id", $compartmentOcid, "--vcn-id", $vcnOcid, "--display-name", "dev-vps-igw")
$igw = if ($igwList -and $igwList.data) { $igwList.data | Where-Object { $_."lifecycle-state" -eq "AVAILABLE" } | Select-Object -First 1 } else { $null }
if (-not $igw) {
    Write-Host "[INFO] Creating Internet Gateway 'dev-vps-igw'..." -ForegroundColor Cyan
    $igw = (Invoke-OciJson -Profile $Profile -Arguments @(
        "network", "internet-gateway", "create",
        "--compartment-id", $compartmentOcid,
        "--vcn-id", $vcnOcid,
        "--display-name", "dev-vps-igw",
        "--is-enabled", "true",
        "--wait-for-state", "AVAILABLE"
    )).data
}
$igwOcid = $igw.id
$state["igwOcid"] = $igwOcid
Write-Host "[OK] Internet Gateway: $igwOcid" -ForegroundColor Green

$rtList = Invoke-OciJson -Profile $Profile -Arguments @("network", "route-table", "list", "--compartment-id", $compartmentOcid, "--vcn-id", $vcnOcid, "--display-name", "dev-vps-rt")
$rt = if ($rtList -and $rtList.data) { $rtList.data | Where-Object { $_."lifecycle-state" -eq "AVAILABLE" } | Select-Object -First 1 } else { $null }
if (-not $rt) {
    Write-Host "[INFO] Creating Route Table 'dev-vps-rt'..." -ForegroundColor Cyan
    $rtTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_rt_rules.json"
    $rtRules = @(
        @{
            destination     = "0.0.0.0/0"
            destinationType = "CIDR_BLOCK"
            networkEntityId = $igwOcid
            description     = "Default route to Internet Gateway"
        }
    ) | ConvertTo-Json -Depth 5 -Compress
    if (-not $rtRules.StartsWith("[")) { $rtRules = "[$rtRules]" }
    Write-Utf8NoBom -Path $rtTmp -Content $rtRules
    try {
        $rt = (Invoke-OciJson -Profile $Profile -Arguments @(
            "network", "route-table", "create",
            "--compartment-id", $compartmentOcid,
            "--vcn-id", $vcnOcid,
            "--display-name", "dev-vps-rt",
            "--route-rules", "file://$rtTmp",
            "--wait-for-state", "AVAILABLE"
        )).data
    } finally {
        Remove-Item -Path $rtTmp -ErrorAction SilentlyContinue
    }
}
$rtOcid = $rt.id
$state["routeTableOcid"] = $rtOcid
Write-Host "[OK] Route Table: $rtOcid" -ForegroundColor Green

# Security List: check existing rules on reuse so IP drift is caught without breaking intentional lockdown
$slList = Invoke-OciJson -Profile $Profile -Arguments @("network", "security-list", "list", "--compartment-id", $compartmentOcid, "--vcn-id", $vcnOcid, "--display-name", "dev-vps-seclist")
$sl = if ($slList -and $slList.data) { $slList.data | Where-Object { $_."lifecycle-state" -eq "AVAILABLE" } | Select-Object -First 1 } else { $null }
if (-not $sl) {
    Write-Host "[INFO] Creating Security List 'dev-vps-seclist' (SSH only from $SshSourceCidr)..." -ForegroundColor Cyan
    $ingressTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_sl_ingress.json"
    $egressTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_sl_egress.json"
    Write-Utf8NoBom -Path $ingressTmp -Content (Build-BootstrapIngressJson -SshCidr $SshSourceCidr)
    Write-Utf8NoBom -Path $egressTmp -Content "[{`"destination`":`"0.0.0.0/0`",`"protocol`":`"all`",`"isStateless`":false,`"description`":`"Allow all outbound traffic`"}]"
    try {
        $sl = (Invoke-OciJson -Profile $Profile -Arguments @(
            "network", "security-list", "create",
            "--compartment-id", $compartmentOcid,
            "--vcn-id", $vcnOcid,
            "--display-name", "dev-vps-seclist",
            "--ingress-security-rules", "file://$ingressTmp",
            "--egress-security-rules", "file://$egressTmp",
            "--wait-for-state", "AVAILABLE"
        )).data
    } finally {
        Remove-Item -Path $ingressTmp, $egressTmp -ErrorAction SilentlyContinue
    }
} else {
    $existingIngress = @()
    if ($sl.PSObject.Properties["ingress-security-rules"] -and $sl."ingress-security-rules") {
        $existingIngress = @($sl."ingress-security-rules")
    }
    $existingSshRules = @($existingIngress | Where-Object { $_.protocol -eq "6" -and $_."tcp-options" -and $_."tcp-options"."destination-port-range".min -eq 22 })
    if ($existingSshRules.Count -eq 0) {
        Write-Host "[OK] Reusing locked-down Security List (no public SSH open). Use 04-lockdown-public-ssh.ps1 -ReopenMyIp if you need break-glass SSH." -ForegroundColor Green
    } else {
        $existingSources = @($existingSshRules | ForEach-Object { $_.source })
        if ($SshSourceCidr -notin $existingSources) {
            if ($UpdateSshIp) {
                Write-Host "[INFO] Updating existing Security List SSH rule to $SshSourceCidr..." -ForegroundColor Cyan
                $ingressTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_sl_ingress.json"
                Write-Utf8NoBom -Path $ingressTmp -Content (Build-BootstrapIngressJson -SshCidr $SshSourceCidr)
                try {
                    Invoke-OciJson -Profile $Profile -Arguments @(
                        "network", "security-list", "update",
                        "--security-list-id", $sl.id,
                        "--ingress-security-rules", "file://$ingressTmp",
                        "--force"
                    ) | Out-Null
                } finally {
                    Remove-Item -Path $ingressTmp -ErrorAction SilentlyContinue
                }
            } else {
                Write-Warning "Existing Security List allows SSH from [$($existingSources -join ', ')], NOT your current IP ($SshSourceCidr). Re-run with -UpdateSshIp or run .\scripts\04-lockdown-public-ssh.ps1 -ReopenMyIp if SSH times out."
            }
        }
    }
}
$slOcid = $sl.id
$state["securityListOcid"] = $slOcid
Write-Host "[OK] Security List: $slOcid" -ForegroundColor Green

$subList = Invoke-OciJson -Profile $Profile -Arguments @("network", "subnet", "list", "--compartment-id", $compartmentOcid, "--vcn-id", $vcnOcid, "--display-name", "dev-vps-subnet")
$sub = if ($subList -and $subList.data) { $subList.data | Where-Object { $_."lifecycle-state" -eq "AVAILABLE" } | Select-Object -First 1 } else { $null }
if (-not $sub) {
    Write-Host "[INFO] Creating Public Subnet 'dev-vps-subnet' (10.0.1.0/24)..." -ForegroundColor Cyan
    $slIdsTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_sl_ids.json"
    Write-Utf8NoBom -Path $slIdsTmp -Content "[`"$slOcid`"]"
    try {
        $sub = (Invoke-OciJson -Profile $Profile -Arguments @(
            "network", "subnet", "create",
            "--compartment-id", $compartmentOcid,
            "--vcn-id", $vcnOcid,
            "--cidr-block", "10.0.1.0/24",
            "--display-name", "dev-vps-subnet",
            "--dns-label", "devvpssub",
            "--route-table-id", $rtOcid,
            "--security-list-ids", "file://$slIdsTmp",
            "--prohibit-public-ip-on-vnic", "false",
            "--wait-for-state", "AVAILABLE"
        )).data
    } finally {
        Remove-Item -Path $slIdsTmp -ErrorAction SilentlyContinue
    }
}
$subnetOcid = $sub.id
$state["subnetOcid"] = $subnetOcid
Write-Host "[OK] Public Subnet: $subnetOcid" -ForegroundColor Green

Save-OciState -State $state | Out-Null

# --- 5. Check for ANY Non-Terminated Existing Instance (Prevents Duplicates) ---
$existingInstances = Invoke-OciJson -Profile $Profile -Arguments @("compute", "instance", "list", "--compartment-id", $compartmentOcid, "--display-name", $DisplayName)
$activeInstance = $null
$wasReused = $false
if ($existingInstances -and $existingInstances.data) {
    $activeInstance = $existingInstances.data | Where-Object { $_."lifecycle-state" -notin @("TERMINATED", "TERMINATING") } | Select-Object -First 1
}

if ($activeInstance) {
    $wasReused = $true
    $lcState = $activeInstance."lifecycle-state"
    Write-Host "[OK] Found existing instance '$DisplayName': $($activeInstance.id) (state=$lcState)" -ForegroundColor Green
    if ($lcState -eq "STOPPED") {
        if ($StartIfStopped) {
            Write-Host "[INFO] Starting stopped instance..." -ForegroundColor Cyan
            Invoke-OciJson -Profile $Profile -Arguments @("compute", "instance", "action", "--instance-id", $activeInstance.id, "--action", "START") | Out-Null
        } else {
            throw "Instance '$DisplayName' ($($activeInstance.id)) already exists in STOPPED state. Re-run with -StartIfStopped to start it, or terminate it first."
        }
    }
} else {
    $ads = @((Invoke-OciJson -Profile $Profile -Arguments @("iam", "availability-domain", "list", "--compartment-id", $tenancyOcid)).data)
    if ($ads.Count -eq 0) { throw "No Availability Domains returned for region $configRegion." }

    Write-Host "[INFO] Looking up latest Canonical Ubuntu 24.04 Minimal ARM64 image in $configRegion..." -ForegroundColor Cyan
    $imgResp = Invoke-OciJson -Profile $Profile -Arguments @(
        "compute", "image", "list",
        "--compartment-id", $compartmentOcid,
        "--operating-system", "Canonical Ubuntu",
        "--operating-system-version", "24.04 Minimal aarch64",
        "--shape", "VM.Standard.A1.Flex",
        "--sort-by", "TIMECREATED",
        "--sort-order", "DESC",
        "--limit", "5"
    )
    $image = if ($imgResp -and $imgResp.data) { @($imgResp.data) | Select-Object -First 1 } else { $null }

    if (-not $image) {
        $imgResp2 = Invoke-OciJson -Profile $Profile -Arguments @(
            "compute", "image", "list",
            "--compartment-id", $compartmentOcid,
            "--operating-system", "Canonical Ubuntu",
            "--operating-system-version", "24.04",
            "--shape", "VM.Standard.A1.Flex",
            "--sort-by", "TIMECREATED",
            "--sort-order", "DESC",
            "--limit", "20"
        )
        if ($imgResp2 -and $imgResp2.data) {
            $image = $imgResp2.data | Where-Object { $_."display-name" -match "aarch64" } | Select-Object -First 1
        }
    }
    if (-not $image) {
        throw "Could not find a Canonical Ubuntu 24.04 aarch64 image for VM.Standard.A1.Flex in $configRegion."
    }
    Write-Host "[OK] Selected Image: $($image.'display-name') ($($image.id))" -ForegroundColor Green

    $shapeTmp = Join-Path ([System.IO.Path]::GetTempPath()) "oci_shape_config.json"
    Write-Utf8NoBom -Path $shapeTmp -Content "{`"ocpus`":$Ocpus,`"memoryInGBs`":$MemoryGB}"

    $attempt = 0
    try {
        while ($true) {
            $attempt++

            # Before retrying after a previous failure (especially transient network/502-504),
            # re-check whether the instance actually got created to prevent duplicates!
            # NEVER launch until a re-check has succeeded.
            if ($attempt -gt 1) {
                $recheckRes = Invoke-OciCommand -Profile $Profile -Arguments @("compute", "instance", "list", "--compartment-id", $compartmentOcid, "--display-name", $DisplayName)
                if ($recheckRes.ExitCode -ne 0) {
                    $rcErrRaw = if ($recheckRes.StdErr) { $recheckRes.StdErr } else { $recheckRes.StdOut }
                    $rcParsed = Parse-OciServiceError -ErrorText $rcErrRaw
                    $rcTransient = ($rcParsed.Status -in @(429, 502, 503, 504)) -or
                        ($rcParsed.Code -in @("TooManyRequests", "ServiceUnavailable", "GatewayTimeout", "BadGateway")) -or
                        (($null -eq $rcParsed.Status) -and ($rcErrRaw -match "RequestException|ConnectionError|ReadTimeout|ConnectTimeout|timed out"))
                    if (-not $rcTransient) {
                        throw "Existing-instance re-check failed with non-transient error:`n$rcErrRaw"
                    }
                    $ts = Get-Date -Format "HH:mm:ss"
                    Write-Warning "[$ts] Existing-instance re-check hit transient error; skipping launch to prevent duplicates and retrying..."
                    if ($MaxRetries -gt 0 -and $attempt -ge $MaxRetries) {
                        throw "Reached MaxRetries ($MaxRetries) while re-checking existing instances."
                    }
                    $jitter = Get-Random -Minimum 0 -Maximum 21
                    $sleepSec = $RetryIntervalSeconds + $jitter
                    Write-Host "Waiting ${sleepSec}s before next re-check (Ctrl+C to stop)..." -ForegroundColor DarkGray
                    Start-Sleep -Seconds $sleepSec
                    continue
                }
                $recheck = if ($recheckRes.StdOut) { $recheckRes.StdOut | ConvertFrom-Json } else { $null }
                if ($recheck -and $recheck.data) {
                    $foundExisting = @($recheck.data | Where-Object { $_."lifecycle-state" -notin @("TERMINATED", "TERMINATING") }) | Select-Object -First 1
                    if ($foundExisting) {
                        $activeInstance = $foundExisting
                        $state["instanceOcid"] = $activeInstance.id
                        $state["displayName"] = $DisplayName
                        Save-OciState -State $state | Out-Null
                        Write-Host "[OK] Previous launch actually succeeded! Found instance: $($activeInstance.id) ($($activeInstance.'lifecycle-state'))" -ForegroundColor Green
                        break
                    }
                }
            }

            foreach ($ad in $ads) {
                $adName = $ad.name
                $ts = Get-Date -Format "HH:mm:ss"
                Write-Host "[$ts] Attempt #$attempt — Launching $DisplayName ($Ocpus OCPU / $MemoryGB GB RAM / $BootVolumeGB GB disk) in $adName..." -ForegroundColor Cyan

                $res = Invoke-OciCommand -Profile $Profile -Arguments @(
                    "compute", "instance", "launch",
                    "--compartment-id", $compartmentOcid,
                    "--availability-domain", $adName,
                    "--display-name", $DisplayName,
                    "--shape", "VM.Standard.A1.Flex",
                    "--shape-config", "file://$shapeTmp",
                    "--image-id", $image.id,
                    "--subnet-id", $subnetOcid,
                    "--boot-volume-size-in-gbs", "$BootVolumeGB",
                    "--ssh-authorized-keys-file", $sshPubPath,
                    "--assign-public-ip", "true"
                )

                if ($res.ExitCode -eq 0) {
                    $activeInstance = ($res.StdOut | ConvertFrom-Json).data
                    # Persist OCID immediately so it is never lost even if waiting is interrupted
                    $state["instanceOcid"] = $activeInstance.id
                    $state["displayName"] = $DisplayName
                    Save-OciState -State $state | Out-Null
                    Write-Host "[SUCCESS] Instance launch accepted! OCID: $($activeInstance.id)" -ForegroundColor Green
                    break
                }

                $errRaw = if ($res.StdErr) { $res.StdErr } else { $res.StdOut }
                $parsedErr = Parse-OciServiceError -ErrorText $errRaw

                $isCapacity = ($parsedErr.Message -match "Out of host capacity|Out of capacity")
                $isRateLimit = ($parsedErr.Status -eq 429) -or ($parsedErr.Code -eq "TooManyRequests")
                $isTransient = ($parsedErr.Status -in @(502, 503, 504)) -or
                    ($parsedErr.Code -in @("ServiceUnavailable", "GatewayTimeout", "BadGateway")) -or
                    (($null -eq $parsedErr.Status) -and ($errRaw -match "RequestException|ConnectionError|ReadTimeout|ConnectTimeout|timed out"))

                if ($isCapacity) {
                    Write-Host "[$ts] Out of host capacity in $adName." -ForegroundColor Yellow
                } elseif ($isRateLimit) {
                    Write-Warning "[$ts] Rate limited (HTTP 429 TooManyRequests). Backing off for 300 seconds..."
                    Start-Sleep -Seconds 300
                } elseif ($isTransient) {
                    Write-Warning "[$ts] Transient network/502-504 error ($($parsedErr.Status) $($parsedErr.Code)). Will re-check existing instances and retry."
                    break
                } else {
                    throw "Non-capacity launch error (stopping immediately):`n$errRaw"
                }
            }

            if ($activeInstance) { break }
            if ($MaxRetries -gt 0 -and $attempt -ge $MaxRetries) {
                throw "Reached MaxRetries ($MaxRetries) without available capacity. Re-run later or try smaller shape (-Ocpus 2 -MemoryGB 12)."
            }

            $jitter = Get-Random -Minimum 0 -Maximum 21
            $sleepSec = $RetryIntervalSeconds + $jitter
            Write-Host "Waiting ${sleepSec}s before next retry (Ctrl+C to stop)..." -ForegroundColor DarkGray
            Start-Sleep -Seconds $sleepSec
        }
    } finally {
        Remove-Item -Path $shapeTmp -ErrorAction SilentlyContinue
    }
}

# --- 6. Poll Instance Until RUNNING (compute instance get has no --wait-for-state) ---
$pollDeadline = (Get-Date).AddMinutes(10)
while ($activeInstance."lifecycle-state" -ne "RUNNING") {
    if ((Get-Date) -gt $pollDeadline) {
        throw "Timed out waiting for instance $($activeInstance.id) to reach RUNNING (last state: $($activeInstance.'lifecycle-state'))."
    }
    if ($activeInstance."lifecycle-state" -in @("TERMINATED", "TERMINATING")) {
        throw "Instance $($activeInstance.id) entered $($activeInstance.'lifecycle-state') state."
    }
    Write-Host "[INFO] Instance state: $($activeInstance.'lifecycle-state') — polling again in 10s..." -ForegroundColor DarkGray
    Start-Sleep -Seconds 10
    $activeInstance = (Invoke-OciJson -Profile $Profile -Arguments @("compute", "instance", "get", "--instance-id", $activeInstance.id)).data
}
Write-Host "[OK] Instance is RUNNING." -ForegroundColor Green

# --- 7. Fetch Public IP, Wait for SSH Port, Save State ---
$vnics = (Invoke-OciJson -Profile $Profile -Arguments @("compute", "instance", "list-vnics", "--instance-id", $activeInstance.id)).data
$publicIp = ($vnics | Select-Object -First 1)."public-ip"

# Read actual shape (and boot volume size on reuse) so reusing a custom VM reports real values
$actualOcpus = $Ocpus
$actualMemoryGB = $MemoryGB
if ($activeInstance.PSObject.Properties["shape-config"] -and $activeInstance."shape-config") {
    $sc = $activeInstance."shape-config"
    if ($sc.PSObject.Properties["ocpus"] -and $null -ne $sc.ocpus) { $actualOcpus = [int]$sc.ocpus }
    if ($sc.PSObject.Properties["memory-in-gbs"] -and $null -ne $sc."memory-in-gbs") { $actualMemoryGB = [int]$sc."memory-in-gbs" }
}

$actualBootGB = $null
if (-not $wasReused) {
    $actualBootGB = $BootVolumeGB
} else {
    $instAd = if ($activeInstance.PSObject.Properties["availability-domain"]) { $activeInstance."availability-domain" } else { $null }
    if ($instAd) {
        $bvaRes = Invoke-OciCommand -Profile $Profile -Arguments @("compute", "boot-volume-attachment", "list", "--compartment-id", $compartmentOcid, "--availability-domain", $instAd, "--instance-id", $activeInstance.id)
        if ($bvaRes.ExitCode -eq 0 -and $bvaRes.StdOut) {
            try {
                $bvas = ($bvaRes.StdOut | ConvertFrom-Json).data
                $bvId = ($bvas | Select-Object -First 1)."boot-volume-id"
                if ($bvId) {
                    $bvRes = Invoke-OciCommand -Profile $Profile -Arguments @("bv", "boot-volume", "get", "--boot-volume-id", $bvId)
                    if ($bvRes.ExitCode -eq 0 -and $bvRes.StdOut) {
                        $bvData = ($bvRes.StdOut | ConvertFrom-Json).data
                        if ($bvData -and $bvData.PSObject.Properties["size-in-gbs"] -and $null -ne $bvData."size-in-gbs") {
                            $actualBootGB = [int]$bvData."size-in-gbs"
                        }
                    }
                }
            } catch {}
        }
    }
    if ($null -eq $actualBootGB -and $state.ContainsKey("bootVolumeGB") -and $null -ne $state["bootVolumeGB"]) {
        $actualBootGB = [int]$state["bootVolumeGB"]
    }
}

$state["instanceOcid"] = $activeInstance.id
$state["displayName"] = $DisplayName
$state["publicIp"] = $publicIp
$state["sshKeyPath"] = $SshKeyPath
$state["ocpus"] = $actualOcpus
$state["memoryGB"] = $actualMemoryGB
if ($null -ne $actualBootGB) {
    $state["bootVolumeGB"] = $actualBootGB
}
$statePath = Save-OciState -State $state

if ($publicIp) {
    Wait-TcpPort -HostIp $publicIp -Port 22 -TimeoutSeconds 180 | Out-Null
}

$diskLabel = if ($null -ne $actualBootGB) { " / $actualBootGB GB Boot Volume" } else { "" }
Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " VPS READY! ($actualOcpus OCPU / $actualMemoryGB GB RAM$diskLabel)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host "Instance OCID : $($activeInstance.id)"
Write-Host "Public IP     : $publicIp"
Write-Host "SSH Key       : $SshKeyPath"
Write-Host "State Saved   : $statePath"
Write-Host ""
Write-Host "Next Steps (copy & run in PowerShell):" -ForegroundColor Cyan
Write-Host "  scp -i `"$SshKeyPath`" .\scripts\03-bootstrap-vps.sh ubuntu@${publicIp}:~/"
Write-Host "  ssh -i `"$SshKeyPath`" ubuntu@${publicIp}"
Write-Host "  # Then inside the VPS (installs tmux first on Minimal image):"
Write-Host "  sudo cloud-init status --wait || true; sudo apt-get -o DPkg::Lock::Timeout=300 update && sudo apt-get -o DPkg::Lock::Timeout=300 install -y tmux"
Write-Host "  chmod +x ~/03-bootstrap-vps.sh && tmux new -s bootstrap '~/03-bootstrap-vps.sh; rc=`$?; echo `"Exit code: `$rc — press Enter`"; read'"
