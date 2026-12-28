<#
.SYNOPSIS
  Exports OS-portable, non-secret configurations from Windows (Claude Code,
  Antigravity, OpenCode, T3 Code, and Git identity) into a clean bundle ready
  to copy to your Linux ARM64 Oracle Cloud VPS.

.DESCRIPTION
  Safely separates:
    - ready-to-apply/       : OS-portable rules, skills, keybindings, themes,
                              workflows, and OpenCode package.json.
    - review-before-apply/  : Settings & MCP JSON files that often contain
                              Windows paths, .ps1 scripts, or API keys and must
                              be reviewed/adapted before activating on Linux.
    - archive-windows-sessions/ (opt-in via -IncludeHistoryArchive):
                              Read-only JSONL prompt history for searching old
                              sessions (never imported into live Linux DBs).

  Automatically EXCLUDES credentials, OAuth tokens, T3 environment-id, SQLite
  databases with Windows paths, node_modules, and Windows .ps1/.exe scripts.
  Scans all exported config files for Windows paths and potential secrets
  without printing any secret values.

.EXAMPLE
  .\scripts\05-export-portable-configs.ps1

.EXAMPLE
  .\scripts\05-export-portable-configs.ps1 -IncludeHistoryArchive
#>

[CmdletBinding()]
param(
    [string]$SourceHome = $HOME,
    [string]$OutputDir = (Join-Path $HOME ".oci-dev-vps\migration-bundle"),
    [switch]$IncludeHistoryArchive,
    [switch]$NoTar
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$script:ExcludedDirNames = @("node_modules", ".git", "__pycache__", ".venv", "venv", "dist", "build")
$script:ExcludedExtensions = @(".ps1", ".psm1", ".psd1", ".exe", ".dll", ".cmd", ".bat", ".msi", ".sqlite", ".sqlite-wal", ".sqlite-shm", ".db", ".db-wal", ".db-shm")
$script:ExportedItems = New-Object System.Collections.Generic.List[string]
$script:SkippedItems = New-Object System.Collections.Generic.List[string]

function Ensure-Directory {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

function Copy-SingleIfPresent {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestPath,
        [Parameter(Mandatory)][string]$Label
    )
    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
        return
    }
    Ensure-Directory -Path (Split-Path -Parent $DestPath)
    Copy-Item -LiteralPath $SourcePath -Destination $DestPath -Force
    $script:ExportedItems.Add($Label)
}

function Copy-FilteredDirectory {
    param(
        [Parameter(Mandatory)][string]$SourceDir,
        [Parameter(Mandatory)][string]$DestDir,
        [Parameter(Mandatory)][string]$Label
    )
    if (-not (Test-Path -LiteralPath $SourceDir -PathType Container)) {
        return
    }

    $sourceRoot = (Resolve-Path -LiteralPath $SourceDir).Path.TrimEnd('\', '/')
    $copiedCount = 0

    $files = Get-ChildItem -LiteralPath $sourceRoot -Recurse -File -Force -ErrorAction SilentlyContinue
    foreach ($file in $files) {
        $relPath = $file.FullName.Substring($sourceRoot.Length).TrimStart('\', '/')
        $segments = $relPath -split '[\\/]'

        $skipDir = $false
        foreach ($seg in $segments[0..([Math]::Max(0, $segments.Length - 2))]) {
            if ($script:ExcludedDirNames -contains $seg.ToLowerInvariant()) {
                $skipDir = $true
                break
            }
        }
        if ($skipDir) {
            continue
        }

        $ext = $file.Extension.ToLowerInvariant()
        if ($script:ExcludedExtensions -contains $ext) {
            $script:SkippedItems.Add("$Label/$($relPath -replace '\\','/') (excluded extension: $ext)")
            continue
        }

        $targetPath = Join-Path $DestDir $relPath
        Ensure-Directory -Path (Split-Path -Parent $targetPath)
        Copy-Item -LiteralPath $file.FullName -Destination $targetPath -Force
        $copiedCount++
    }

    if ($copiedCount -gt 0) {
        $script:ExportedItems.Add("$Label/ ($copiedCount file(s))")
    }
}

function Export-PortableGitIdentity {
    param(
        [Parameter(Mandatory)][string]$GitConfigPath,
        [Parameter(Mandatory)][string]$DestScriptPath
    )
    if (-not (Test-Path -LiteralPath $GitConfigPath -PathType Leaf)) {
        return
    }

    $allowed = @{
        "user.name"             = $null
        "user.email"            = $null
        "init.defaultbranch"    = $null
        "pull.rebase"           = $null
        "push.autosetupremote"  = $null
    }

    $section = ""
    foreach ($rawLine in (Get-Content -LiteralPath $GitConfigPath -ErrorAction SilentlyContinue)) {
        $line = $rawLine.Trim()
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith("#") -or $line.StartsWith(";")) {
            continue
        }
        if ($line -match '^\[([^\s\]]+)(?:\s+"([^"]+)")?\]$') {
            $section = $Matches[1].ToLowerInvariant()
            if ($Matches[2]) {
                $section = "" # Skip subsection blocks (e.g., [credential "..."], [includeIf "..."])
            }
            continue
        }
        if ($section -and ($line -match '^([A-Za-z0-9_-]+)\s*=\s*(.+)$')) {
            $key = "$section.$($Matches[1].ToLowerInvariant())"
            if ($allowed.ContainsKey($key)) {
                $val = $Matches[2].Trim()
                if (($val.StartsWith('"') -and $val.EndsWith('"')) -or ($val.StartsWith("'") -and $val.EndsWith("'"))) {
                    if ($val.Length -ge 2) {
                        $val = $val.Substring(1, $val.Length - 2)
                    }
                }
                $allowed[$key] = $val
            }
        }
    }

    $commands = New-Object System.Collections.Generic.List[string]
    $commands.Add("#!/usr/bin/env bash")
    $commands.Add("# Portable Git settings extracted from Windows ~/.gitconfig")
    $commands.Add("# Excludes Windows credential.helper (GCM), core.autocrlf, and Windows paths.")
    $commands.Add("set -euo pipefail")
    $commands.Add("")

    $keyMap = @(
        @{ Lookup = "user.name";            GitKey = "user.name" },
        @{ Lookup = "user.email";           GitKey = "user.email" },
        @{ Lookup = "init.defaultbranch";   GitKey = "init.defaultBranch" },
        @{ Lookup = "pull.rebase";          GitKey = "pull.rebase" },
        @{ Lookup = "push.autosetupremote"; GitKey = "push.autoSetupRemote" }
    )

    $count = 0
    foreach ($entry in $keyMap) {
        $val = $allowed[$entry.Lookup]
        if (-not [string]::IsNullOrWhiteSpace($val)) {
            $escaped = $val.Replace("'", "'""'""'")
            $commands.Add("git config --global $($entry.GitKey) '$escaped'")
            $count++
        }
    }

    if ($count -gt 0) {
        Ensure-Directory -Path (Split-Path -Parent $DestScriptPath)
        $lfText = ($commands -join "`n") + "`n"
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($DestScriptPath, $lfText, $utf8NoBom)
        $script:ExportedItems.Add("review-before-apply/git-identity-commands.sh ($count setting(s))")
    }
}

function Scan-ExportedConfigs {
    param([Parameter(Mandatory)][string]$RootDir)

    $findings = New-Object System.Collections.Generic.List[PSCustomObject]
    $scanDirs = @("ready-to-apply", "review-before-apply")
    $textExtensions = @(".json", ".jsonc", ".md", ".txt", ".yaml", ".yml", ".toml", ".sh", ".mjs", ".js", ".ts", ".conf", ".ini", "")

    $windowsPathRegex = '(?<![A-Za-z0-9_])([A-Za-z]:[\\/])|(?i)(\.ps1\b|\.exe\b|\.cmd\b|\.bat\b|powershell|pwsh\.exe|cmd\.exe|%USERPROFILE%|%APPDATA%|[\\/]AppData[\\/])'
    $secretTokenRegex = '(sk-[A-Za-z0-9_-]{12,}|ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AIza[0-9A-Za-z\-_]{25,}|xox[baprs]-[A-Za-z0-9-]{10,}|Bearer\s+[A-Za-z0-9._-]{16,})'
    $secretFieldRegex = '"(?i)(api[_-]?key|access[_-]?token|auth[_-]?token|secret[_-]?key|client[_-]?secret|password|cookie|private[_-]?key)"\s*:\s*"([^$"{][^"]{5,})"'

    foreach ($sub in $scanDirs) {
        $dirPath = Join-Path $RootDir $sub
        if (-not (Test-Path -LiteralPath $dirPath -PathType Container)) {
            continue
        }
        $files = Get-ChildItem -LiteralPath $dirPath -Recurse -File -Force -ErrorAction SilentlyContinue
        foreach ($file in $files) {
            if ($textExtensions -notcontains $file.Extension.ToLowerInvariant()) {
                continue
            }
            $relPath = $file.FullName.Substring($RootDir.Length).TrimStart('\', '/') -replace '\\', '/'
            $lineNum = 0
            foreach ($line in (Get-Content -LiteralPath $file.FullName -ErrorAction SilentlyContinue)) {
                $lineNum++
                if ($line -match $windowsPathRegex) {
                    $findings.Add([PSCustomObject]@{
                        File     = $relPath
                        Line     = $lineNum
                        Category = "WINDOWS_PATH_OR_SCRIPT"
                        Hint     = "Contains a Windows path, shell, or .ps1/.exe reference — adapt for Linux."
                    })
                }
                if (($line -match $secretTokenRegex) -or ($line -match $secretFieldRegex)) {
                    $findings.Add([PSCustomObject]@{
                        File     = $relPath
                        Line     = $lineNum
                        Category = "POSSIBLE_SECRET"
                        Hint     = "Looks like an inline API key, token, cookie, or secret — review before copying."
                    })
                }
            }
        }
    }

    return $findings
}

# ── 1. Prepare clean output directories ────────────────────────────────────────
$sourceRoot = (Resolve-Path -LiteralPath $SourceHome).Path
$stagingDir = Join-Path $OutputDir "staging"
$archivePath = Join-Path $OutputDir "portable-configs.tar.gz"

if (Test-Path -LiteralPath $stagingDir) {
    Remove-Item -LiteralPath $stagingDir -Recurse -Force
}
Ensure-Directory -Path $stagingDir
Ensure-Directory -Path (Join-Path $stagingDir "ready-to-apply")
Ensure-Directory -Path (Join-Path $stagingDir "review-before-apply")

Write-Host ""
Write-Host "=== Portable Config Exporter (Windows -> Linux ARM64 VPS) ===" -ForegroundColor Cyan
Write-Host "Source home : $sourceRoot"
Write-Host "Output dir  : $OutputDir"
Write-Host ""

# ── 2. Export OS-portable files (ready-to-apply/) ──────────────────────────────
$readyDir = Join-Path $stagingDir "ready-to-apply"

# Claude Code
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".claude\CLAUDE.md") `
    -DestPath (Join-Path $readyDir "claude\CLAUDE.md") `
    -Label "ready-to-apply/claude/CLAUDE.md"
Copy-FilteredDirectory -SourceDir (Join-Path $sourceRoot ".claude\skills") `
    -DestDir (Join-Path $readyDir "claude\skills") `
    -Label "ready-to-apply/claude/skills"

# Google Antigravity (agy)
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".gemini\GEMINI.md") `
    -DestPath (Join-Path $readyDir "gemini\GEMINI.md") `
    -Label "ready-to-apply/gemini/GEMINI.md"
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".gemini\keybindings.json") `
    -DestPath (Join-Path $readyDir "gemini\keybindings.json") `
    -Label "ready-to-apply/gemini/keybindings.json"
Copy-FilteredDirectory -SourceDir (Join-Path $sourceRoot ".gemini\skills") `
    -DestDir (Join-Path $readyDir "gemini\skills") `
    -Label "ready-to-apply/gemini/skills"
Copy-FilteredDirectory -SourceDir (Join-Path $sourceRoot ".gemini\antigravity\skills") `
    -DestDir (Join-Path $readyDir "gemini\antigravity-skills") `
    -Label "ready-to-apply/gemini/antigravity-skills"

# OpenCode
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".config\opencode\AGENTS.md") `
    -DestPath (Join-Path $readyDir "opencode\AGENTS.md") `
    -Label "ready-to-apply/opencode/AGENTS.md"
Copy-FilteredDirectory -SourceDir (Join-Path $sourceRoot ".config\opencode\skills") `
    -DestDir (Join-Path $readyDir "opencode\skills") `
    -Label "ready-to-apply/opencode/skills"
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".config\opencode\package.json") `
    -DestPath (Join-Path $readyDir "opencode\package.json") `
    -Label "ready-to-apply/opencode/package.json"

# T3 Code
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".t3\userdata\keybindings.json") `
    -DestPath (Join-Path $readyDir "t3\keybindings.json") `
    -Label "ready-to-apply/t3/keybindings.json"
Copy-FilteredDirectory -SourceDir (Join-Path $sourceRoot ".t3\userdata\themes") `
    -DestDir (Join-Path $readyDir "t3\themes") `
    -Label "ready-to-apply/t3/themes"
Copy-FilteredDirectory -SourceDir (Join-Path $sourceRoot ".t3\workflows") `
    -DestDir (Join-Path $readyDir "t3\workflows") `
    -Label "ready-to-apply/t3/workflows"

# ── 3. Export settings/MCP files requiring review (review-before-apply/) ───────
$reviewDir = Join-Path $stagingDir "review-before-apply"

Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".claude\settings.json") `
    -DestPath (Join-Path $reviewDir "claude-settings.json") `
    -Label "review-before-apply/claude-settings.json"
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".gemini\settings.json") `
    -DestPath (Join-Path $reviewDir "gemini-settings.json") `
    -Label "review-before-apply/gemini-settings.json"
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".gemini\mcp_config.json") `
    -DestPath (Join-Path $reviewDir "gemini-mcp_config.json") `
    -Label "review-before-apply/gemini-mcp_config.json"
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".config\opencode\opencode.json") `
    -DestPath (Join-Path $reviewDir "opencode-opencode.json") `
    -Label "review-before-apply/opencode-opencode.json"
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".config\opencode\opencode.jsonc") `
    -DestPath (Join-Path $reviewDir "opencode-opencode.jsonc") `
    -Label "review-before-apply/opencode-opencode.jsonc"
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".config\opencode\cli.json") `
    -DestPath (Join-Path $reviewDir "opencode-cli.json") `
    -Label "review-before-apply/opencode-cli.json"
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".t3\userdata\settings.json") `
    -DestPath (Join-Path $reviewDir "t3-settings.json") `
    -Label "review-before-apply/t3-settings.json"
Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".t3\userdata\client-settings.json") `
    -DestPath (Join-Path $reviewDir "t3-client-settings.json") `
    -Label "review-before-apply/t3-client-settings.json"

Export-PortableGitIdentity -GitConfigPath (Join-Path $sourceRoot ".gitconfig") `
    -DestScriptPath (Join-Path $reviewDir "git-identity-commands.sh")

# Flag any PowerShell helper scripts in ~/.config/opencode so the user knows they were skipped
$opencodeDir = Join-Path $sourceRoot ".config\opencode"
if (Test-Path -LiteralPath $opencodeDir -PathType Container) {
    foreach ($psFile in (Get-ChildItem -LiteralPath $opencodeDir -Filter "*.ps1" -File -ErrorAction SilentlyContinue)) {
        $script:SkippedItems.Add("~/.config/opencode/$($psFile.Name) (Windows PowerShell script — rewrite in bash or skip on Linux)")
    }
}

# ── 4. Optional read-only history archive ──────────────────────────────────────
if ($IncludeHistoryArchive) {
    $archiveDir = Join-Path $stagingDir "archive-windows-sessions"
    Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".claude\history.jsonl") `
        -DestPath (Join-Path $archiveDir "claude-history.jsonl") `
        -Label "archive-windows-sessions/claude-history.jsonl"
    Copy-SingleIfPresent -SourcePath (Join-Path $sourceRoot ".gemini\history.jsonl") `
        -DestPath (Join-Path $archiveDir "gemini-history.jsonl") `
        -Label "archive-windows-sessions/gemini-history.jsonl"
}

# ── 5. Run portability & secret safety scan ────────────────────────────────────
$findings = Scan-ExportedConfigs -RootDir $stagingDir

$manifestLines = New-Object System.Collections.Generic.List[string]
$manifestLines.Add("Portable Config Export Manifest")
$manifestLines.Add("Generated (UTC): $([DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ'))")
$manifestLines.Add("")
$manifestLines.Add("EXPORTED:")
if ($script:ExportedItems.Count -eq 0) {
    $manifestLines.Add("  (none found)")
} else {
    foreach ($item in $script:ExportedItems) { $manifestLines.Add("  + $item") }
}
$manifestLines.Add("")
$manifestLines.Add("INTENTIONALLY EXCLUDED (re-authenticate / recreate cleanly on Linux):")
$manifestLines.Add("  - Credentials & OAuth tokens (.credentials.json, .claude.json, Antigravity credential-user-scope, T3 secrets/clerk/providers)")
$manifestLines.Add("  - Machine identity (~/.t3/userdata/environment-id, ~/.t3/usage-host-id)")
$manifestLines.Add("  - OS-bound SQLite DBs & session folders (statev2.sqlite*, opencode.db*, .claude/projects/, .gemini/conversations/, .gemini/brain/)")
$manifestLines.Add("  - Windows binaries, node_modules/, and *.ps1/*.exe/*.cmd/*.bat scripts")
if ($script:SkippedItems.Count -gt 0) {
    $manifestLines.Add("")
    $manifestLines.Add("SKIPPED FILES DETECTED:")
    foreach ($s in $script:SkippedItems) { $manifestLines.Add("  - $s") }
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $stagingDir "MANIFEST.txt"), ($manifestLines -join "`n") + "`n", $utf8NoBom)

$reportLines = New-Object System.Collections.Generic.List[string]
$reportLines.Add("Portability & Secret Safety Scan Report")
$reportLines.Add("Note: Secret values are NEVER printed here — inspect the listed file and line number directly.")
$reportLines.Add("")
if ($findings.Count -eq 0) {
    $reportLines.Add("No Windows paths, PowerShell scripts, or inline secrets detected.")
} else {
    foreach ($f in $findings) {
        $reportLines.Add("[$($f.Category)] $($f.File):$($f.Line) -- $($f.Hint)")
    }
}
[System.IO.File]::WriteAllText((Join-Path $stagingDir "SCAN-REPORT.txt"), ($reportLines -join "`n") + "`n", $utf8NoBom)

# ── 6. Print summary & scan warnings ───────────────────────────────────────────
Write-Host "Exported items ($($script:ExportedItems.Count)):" -ForegroundColor Green
foreach ($item in $script:ExportedItems) {
    Write-Host "  + $item"
}

if ($script:SkippedItems.Count -gt 0) {
    Write-Host ""
    Write-Host "Skipped Windows-specific items ($($script:SkippedItems.Count)):" -ForegroundColor Yellow
    foreach ($s in $script:SkippedItems) {
        Write-Host "  - $s"
    }
}

$secretFindings = @($findings | Where-Object { $_.Category -eq "POSSIBLE_SECRET" })
$winFindings = @($findings | Where-Object { $_.Category -eq "WINDOWS_PATH_OR_SCRIPT" })

Write-Host ""
if ($findings.Count -eq 0) {
    Write-Host "[OK] Safety scan clean: 0 Windows path references, 0 inline secret patterns." -ForegroundColor Green
} else {
    if ($winFindings.Count -gt 0) {
        Write-Host "[REVIEW] Found $($winFindings.Count) Windows path/script reference(s) to adapt for Linux:" -ForegroundColor Yellow
        foreach ($f in $winFindings) {
            Write-Host "  $($f.File):$($f.Line)"
        }
    }
    if ($secretFindings.Count -gt 0) {
        Write-Host "[WARNING] Found $($secretFindings.Count) possible inline secret(s) (values redacted):" -ForegroundColor Red
        foreach ($f in $secretFindings) {
            Write-Host "  $($f.File):$($f.Line)"
        }
        Write-Host "  Inspect those lines in $stagingDir before copying to the VPS!" -ForegroundColor Red
    }
}

if ($IncludeHistoryArchive) {
    Write-Host ""
    Write-Host "[NOTE] -IncludeHistoryArchive included raw prompt history logs; remember they may contain pasted snippets or tokens." -ForegroundColor Yellow
}

# ── 7. Compress to .tar.gz for clean Linux extraction ────────────────────────────
$tarCreated = $false
if (-not $NoTar) {
    $tarCmd = Get-Command "tar.exe" -ErrorAction SilentlyContinue
    if (-not $tarCmd) {
        $tarCmd = Get-Command "tar" -ErrorAction SilentlyContinue
    }
    if ($tarCmd) {
        if (Test-Path -LiteralPath $archivePath) {
            Remove-Item -LiteralPath $archivePath -Force
        }
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            $errFile = [System.IO.Path]::GetTempFileName()
            try {
                & $tarCmd.Source -czf $archivePath -C $stagingDir . 2>$errFile
                $rc = $LASTEXITCODE
                if ($rc -ne 0) {
                    $errText = Get-Content -LiteralPath $errFile -Raw -ErrorAction SilentlyContinue
                    throw "tar exited with code ${rc}: $errText"
                }
                $tarCreated = $true
            } finally {
                Remove-Item -LiteralPath $errFile -Force -ErrorAction SilentlyContinue
            }
        } finally {
            $ErrorActionPreference = $prevEap
        }
    } else {
        Write-Warning "tar was not found in PATH; skipping archive creation. Use the staging folder directly: $stagingDir"
    }
}

Write-Host ""
Write-Host "=== Next Steps ===" -ForegroundColor Cyan
Write-Host "1. Review flagged files in: $stagingDir\SCAN-REPORT.txt"
if ($tarCreated) {
    Write-Host "2. Archive created at     : $archivePath"
    Write-Host "   (If you edit files in staging/, re-run: tar -czf `"$archivePath`" -C `"$stagingDir`" .)"
    Write-Host "3. Copy to VPS over Tailscale:"
    Write-Host "   scp `"$archivePath`" dev@oci-dev-vps:~/"
    Write-Host "4. Extract on VPS as dev:"
    Write-Host "   ssh dev@oci-dev-vps 'mkdir -p ~/migration-bundle && tar -xzf ~/portable-configs.tar.gz -C ~/migration-bundle && cat ~/migration-bundle/MANIFEST.txt'"
} else {
    Write-Host "2. Staging folder ready at: $stagingDir"
}
Write-Host "5. Follow docs/06-windows-to-vps-migration.md to apply configs, install Linux MCP servers, and link T3 environments."
Write-Host ""
