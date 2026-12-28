# ==============================================================================
# _oci-common.ps1 — Shared OCI CLI helpers for Windows PowerShell 5.1 & 7+
# Dot-sourced by 01-, 02-, 04-, resize-vps.ps1, and check-cost.ps1.
# ==============================================================================

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )
    $parent = Split-Path -Path $Path -Parent
    if ($parent -and -not (Test-Path $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
}

function Get-OciStatePath {
    return (Join-Path (Join-Path $HOME ".oci-dev-vps") "state.json")
}

function Read-OciState {
    $path = Get-OciStatePath
    $state = @{}
    if (Test-Path $path) {
        $loaded = Get-Content -Path $path -Raw | ConvertFrom-Json
        if ($loaded) {
            foreach ($prop in $loaded.PSObject.Properties) {
                $state[$prop.Name] = $prop.Value
            }
        }
    }
    return $state
}

function Save-OciState {
    param([hashtable]$State)
    $path = Get-OciStatePath
    Write-Utf8NoBom -Path $path -Content ($State | ConvertTo-Json -Depth 6)
    return $path
}

function Get-OciConfigValue {
    param(
        [Parameter(Mandatory = $true)][string]$ConfigPath,
        [Parameter(Mandatory = $true)][string]$ProfileName,
        [Parameter(Mandatory = $true)][string]$Key
    )
    $inProfile = $false
    foreach ($line in Get-Content -Path $ConfigPath) {
        $trimmed = $line.Trim()
        if ($trimmed -match '^\[(.+)\]$') {
            $inProfile = ($Matches[1].Trim() -eq $ProfileName)
            continue
        }
        if ($inProfile -and $trimmed -match "^$Key\s*=\s*(.+)$") {
            return $Matches[1].Trim()
        }
    }
    return $null
}

function Invoke-OciCommand {
    <#
    .SYNOPSIS
        Safely runs `oci` under both Windows PowerShell 5.1 and PowerShell 7+.
        Separates stdout and stderr via temp files with local Continue error
        action so stderr progress lines (e.g., --wait-for-state) NEVER trigger
        terminating NativeCommandError or corrupt JSON stdout.
    #>
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [string]$Profile = "DEFAULT",
        [switch]$NoProfile
    )

    $fullArgs = if ($NoProfile) { @($Arguments) } else { @("--profile", $Profile) + @($Arguments) }
    $id = [System.Guid]::NewGuid().ToString("N")
    $outFile = Join-Path ([System.IO.Path]::GetTempPath()) "oci_out_$id.txt"
    $errFile = Join-Path ([System.IO.Path]::GetTempPath()) "oci_err_$id.txt"

    $prevPref = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        & oci @fullArgs 1> $outFile 2> $errFile
        $code = $LASTEXITCODE
        $stdout = if (Test-Path $outFile) { [System.IO.File]::ReadAllText($outFile) } else { "" }
        $stderr = if (Test-Path $errFile) { [System.IO.File]::ReadAllText($errFile) } else { "" }
        return [PSCustomObject]@{
            ExitCode = $code
            StdOut   = $stdout.Trim()
            StdErr   = $stderr.Trim()
        }
    } finally {
        $ErrorActionPreference = $prevPref
        Remove-Item -Path $outFile, $errFile -ErrorAction SilentlyContinue
    }
}

function Invoke-OciJson {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [string]$Profile = "DEFAULT"
    )
    $res = Invoke-OciCommand -Arguments $Arguments -Profile $Profile
    if ($res.ExitCode -ne 0) {
        $details = if ($res.StdErr) { $res.StdErr } else { $res.StdOut }
        throw "OCI CLI failed (exit $($res.ExitCode)): oci $($Arguments -join ' ')`n$details"
    }
    if ([string]::IsNullOrWhiteSpace($res.StdOut)) { return $null }
    try {
        return ($res.StdOut | ConvertFrom-Json)
    } catch {
        throw "Failed to parse JSON from OCI CLI (`oci $($Arguments -join ' ')`):`n$($res.StdOut)"
    }
}

function Parse-OciServiceError {
    <#
    .SYNOPSIS
        Extracts structured status/code/message from OCI CLI ServiceError JSON.
    #>
    param([string]$ErrorText)
    $result = [PSCustomObject]@{
        Status  = $null
        Code    = ""
        Message = $ErrorText
        Parsed  = $false
    }
    if ([string]::IsNullOrWhiteSpace($ErrorText)) { return $result }

    $startIdx = $ErrorText.IndexOf("{")
    $endIdx = $ErrorText.LastIndexOf("}")
    if ($startIdx -ge 0 -and $endIdx -gt $startIdx) {
        $jsonSlice = $ErrorText.Substring($startIdx, $endIdx - $startIdx + 1)
        try {
            $obj = $jsonSlice | ConvertFrom-Json
            if ($obj.PSObject.Properties["status"]) { $result.Status = [int]$obj.status }
            if ($obj.PSObject.Properties["code"]) { $result.Code = [string]$obj.code }
            if ($obj.PSObject.Properties["message"]) { $result.Message = [string]$obj.message }
            $result.Parsed = $true
        } catch {
            # Leave raw fallback
        }
    }
    return $result
}

function Get-OciBudgetCommandPaths {
    <#
    .SYNOPSIS
        Detects exact OCI CLI subcommand paths for budgets and alert-rules
        (OCI CLI 3.x uses `budgets budget budget` and `budgets budget alert-rule`).
        Note: OCI CLI exits with code 2 and prints group `--help` to stderr even
        when valid, so we inspect combined stdout+stderr instead of ExitCode.
    #>
    param([string]$Profile = "DEFAULT")

    $budgetCmd = @("budgets", "budget", "budget")
    $probe1 = Invoke-OciCommand -Arguments @("budgets", "budget", "budget", "--help") -NoProfile
    $text1 = "$($probe1.StdOut)`n$($probe1.StdErr)"
    if (($text1 -match "No such command") -or ($text1 -notmatch "(?m)^\s+list\b")) {
        $budgetCmd = @("budgets", "budget")
    }

    $alertCmd = @("budgets", "budget", "alert-rule")
    $probe2 = Invoke-OciCommand -Arguments @("budgets", "budget", "alert-rule", "--help") -NoProfile
    $text2 = "$($probe2.StdOut)`n$($probe2.StdErr)"
    if (($text2 -match "No such command") -or ($text2 -notmatch "(?m)^\s+list\b")) {
        $alertCmd = @("budgets", "alert-rule")
    }

    return [PSCustomObject]@{
        BudgetCmd    = $budgetCmd
        AlertRuleCmd = $alertCmd
    }
}

function Assert-OciPreflightAndHomeRegion {
    param([string]$Profile = "DEFAULT")

    if (-not (Get-Command oci -ErrorAction SilentlyContinue)) {
        throw "OCI CLI ('oci') not found in PATH. Install it first: uv tool install oci-cli"
    }

    $ociConfigPath = Join-Path $HOME ".oci\config"
    if (-not (Test-Path $ociConfigPath)) {
        throw "OCI config not found at $ociConfigPath. Run 'oci setup bootstrap' first."
    }

    $tenancyOcid = Get-OciConfigValue -ConfigPath $ociConfigPath -ProfileName $Profile -Key "tenancy"
    $configRegion = Get-OciConfigValue -ConfigPath $ociConfigPath -ProfileName $Profile -Key "region"
    if (-not $tenancyOcid -or -not $configRegion) {
        throw "Could not read 'tenancy' or 'region' from [$Profile] in $ociConfigPath."
    }

    $regions = (Invoke-OciJson -Arguments @("iam", "region-subscription", "list") -Profile $Profile).data
    $homeRegionObj = $regions | Where-Object { $_."is-home-region" -eq $true } | Select-Object -First 1
    if (-not $homeRegionObj) {
        throw "Could not determine tenancy Home Region."
    }
    $homeRegion = $homeRegionObj."region-name"
    if ($homeRegion -ne $configRegion) {
        throw "SAFETY STOP: Your OCI CLI region '$configRegion' does not match your Home Region '$homeRegion'. Always Free ONLY applies in your Home Region!"
    }

    return [PSCustomObject]@{
        TenancyOcid = $tenancyOcid
        HomeRegion  = $homeRegion
        ConfigPath  = $ociConfigPath
    }
}
