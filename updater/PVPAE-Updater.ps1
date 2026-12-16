<#
.SYNOPSIS
    Lightweight GitHub watcher and auto-updater for the PVPAE WoW addon.
.DESCRIPTION
    Polls a GitHub repository branch using conditional ETag requests (0 API quota on 304)
    and syncs addon files into the user's World of Warcraft _forever_\Interface\AddOns\PVPAE folder.
    Zero external dependencies — runs natively on Windows PowerShell 5.1.
#>
[CmdletBinding()]
param(
    [string]$Owner = "7AC0B95",
    [string]$Repo = "PvPAE",
    [string]$Branch = "main",
    [switch]$Once,
    [switch]$Tray,
    [switch]$LaunchTray,
    [switch]$Configure
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Enforce TLS 1.2 for GitHub API on Windows PowerShell 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

#region Constants & Paths
$script:AppDataDir          = Join-Path $env:LOCALAPPDATA "PVPAE-Updater"
$script:ConfigPath          = Join-Path $script:AppDataDir "config.json"
$script:StatePath           = Join-Path $script:AppDataDir "state.json"
$script:LogPath             = Join-Path $script:AppDataDir "updater.log"
$script:MutexName           = "Local\PVPAE-Updater-Watcher"
$script:PollIntervalSeconds = 20
$script:MaxLogBytes         = 524288 # 512 KB
$script:AddonSubDir         = "PVPAE"

$script:ExcludedTopDirs = @(
    ".git",
    ".github",
    "updater"
)

$script:ExcludedFiles = @(
    ".gitignore",
    ".gitattributes",
    "AGENTS.md",
    "GEMINI.md",
    "README.md",
    "LICENSE",
    "LICENSE.md"
)
#endregion

#region Logging
function Ensure-AppDataDir {
    if (-not (Test-Path -LiteralPath $script:AppDataDir)) {
        New-Item -ItemType Directory -Path $script:AppDataDir -Force | Out-Null
    }
}

function Write-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet("INFO", "OK", "WARN", "ERROR")][string]$Level = "INFO"
    )
    Ensure-AppDataDir
    $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $line = "[$ts] [$Level] $Message"

    try {
        if ((Test-Path -LiteralPath $script:LogPath) -and ((Get-Item -LiteralPath $script:LogPath).Length -gt $script:MaxLogBytes)) {
            $oldLog = "$($script:LogPath).old"
            if (Test-Path -LiteralPath $oldLog) {
                Remove-Item -LiteralPath $oldLog -Force -ErrorAction SilentlyContinue
            }
            Move-Item -LiteralPath $script:LogPath -Destination $oldLog -Force -ErrorAction SilentlyContinue
        }
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8
    } catch {
        # Ignore transient log-file lock errors
    }

    if (-not $Tray -and -not $LaunchTray) {
        $color = switch ($Level) {
            "OK"    { "Green" }
            "WARN"  { "Yellow" }
            "ERROR" { "Red" }
            default { "Gray" }
        }
        Write-Host $line -ForegroundColor $color
    }
}
#endregion

#region Config & State
function Load-JsonFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json)
    } catch {
        Write-Log "Failed to parse JSON file '$Path': $($_.Exception.Message)" "WARN"
        return $null
    }
}

function Save-JsonFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Data
    )
    Ensure-AppDataDir
    $json = $Data | ConvertTo-Json -Depth 6
    Set-Content -LiteralPath $Path -Value $json -Encoding UTF8
}

function Get-Config {
    $cfg = Load-JsonFile -Path $script:ConfigPath
    if ($null -eq $cfg) { return $null }

    return [PSCustomObject]@{
        owner     = if ($cfg.PSObject.Properties["owner"] -and $cfg.owner) { [string]$cfg.owner } else { $Owner }
        repo      = if ($cfg.PSObject.Properties["repo"] -and $cfg.repo) { [string]$cfg.repo } else { $Repo }
        branch    = if ($cfg.PSObject.Properties["branch"] -and $cfg.branch) { [string]$cfg.branch } else { $Branch }
        addonPath = if ($cfg.PSObject.Properties["addonPath"]) { [string]$cfg.addonPath } else { "" }
    }
}

function Save-Config {
    param(
        [string]$CfgOwner,
        [string]$CfgRepo,
        [string]$CfgBranch,
        [string]$AddonPath
    )
    $obj = [ordered]@{
        owner     = $CfgOwner
        repo      = $CfgRepo
        branch    = $CfgBranch
        addonPath = $AddonPath
    }
    Save-JsonFile -Path $script:ConfigPath -Data $obj
}

function Get-State {
    $st = Load-JsonFile -Path $script:StatePath
    $managed = @()
    if ($null -ne $st -and $st.PSObject.Properties["managedFiles"] -and $null -ne $st.managedFiles) {
        $managed = @($st.managedFiles | ForEach-Object { [string]$_ })
    }
    return [PSCustomObject]@{
        lastCommitSha     = if ($st -and $st.PSObject.Properties["lastCommitSha"]) { [string]$st.lastCommitSha } else { "" }
        etag              = if ($st -and $st.PSObject.Properties["etag"]) { [string]$st.etag } else { "" }
        lastSyncUtc       = if ($st -and $st.PSObject.Properties["lastSyncUtc"]) { [string]$st.lastSyncUtc } else { "" }
        lastCommitMessage = if ($st -and $st.PSObject.Properties["lastCommitMessage"]) { [string]$st.lastCommitMessage } else { "" }
        addonVersion      = if ($st -and $st.PSObject.Properties["addonVersion"]) { [string]$st.addonVersion } else { "" }
        managedFiles      = $managed
    }
}

function Save-State {
    param($StateObj)
    $obj = [ordered]@{
        lastCommitSha     = [string]$StateObj.lastCommitSha
        etag              = [string]$StateObj.etag
        lastSyncUtc       = [string]$StateObj.lastSyncUtc
        lastCommitMessage = [string]$StateObj.lastCommitMessage
        addonVersion      = [string]$StateObj.addonVersion
        managedFiles      = @($StateObj.managedFiles)
    }
    Save-JsonFile -Path $script:StatePath -Data $obj
}
#endregion

#region WoW Path Helpers
function Normalize-AddonPath {
    param([string]$InputPath)
    if ([string]::IsNullOrWhiteSpace($InputPath)) { return "" }
    $p = $InputPath.Trim().Trim('"').Trim("'").TrimEnd('\', '/')
    if ([string]::IsNullOrWhiteSpace($p)) { return "" }

    $leaf = Split-Path -Path $p -Leaf
    if ($leaf -ieq "AddOns") {
        return (Join-Path $p "PVPAE")
    }
    if ($leaf -ieq "_forever_") {
        return (Join-Path $p "Interface\AddOns\PVPAE")
    }
    return $p
}

function Find-WowAddonPaths {
    $found = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    $relCandidates = @(
        "Games\World of Warcraft\_forever_\Interface\AddOns",
        "World of Warcraft\_forever_\Interface\AddOns",
        "Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns",
        "Program Files\World of Warcraft\_forever_\Interface\AddOns",
        "Blizzard\World of Warcraft\_forever_\Interface\AddOns"
    )

    foreach ($drive in [System.IO.DriveInfo]::GetDrives()) {
        if ($drive.DriveType -ne [System.IO.DriveType]::Fixed -or -not $drive.IsReady) { continue }
        $root = $drive.RootDirectory.FullName
        foreach ($rel in $relCandidates) {
            $candidate = Join-Path $root $rel
            if (Test-Path -LiteralPath $candidate) {
                $norm = Normalize-AddonPath -InputPath $candidate
                if ($seen.Add($norm)) {
                    $found.Add($norm)
                }
            }
        }
    }

    # Check if script is located inside an AddOns\PVPAE\updater folder
    $parentDir = Split-Path -Path $PSScriptRoot -Parent
    if ($parentDir -and ((Split-Path -Path $parentDir -Leaf) -ieq "PVPAE")) {
        $grandParent = Split-Path -Path $parentDir -Parent
        if ($grandParent -and ((Split-Path -Path $grandParent -Leaf) -ieq "AddOns")) {
            if ($seen.Add($parentDir)) {
                $found.Add($parentDir)
            }
        }
    }

    return @($found)
}

function Select-FolderDialog {
    param([string]$Description = "Select your WoW _forever_\Interface\AddOns folder (or AddOns\PVPAE)")
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = $Description
    $dialog.ShowNewFolderButton = $true
    $result = $dialog.ShowDialog()
    if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
        return $dialog.SelectedPath
    }
    return ""
}
#endregion

#region GitHub API & File Sync
function Get-GitHubHeaders {
    param([string]$ETag)
    $headers = @{
        "User-Agent"           = "PVPAE-Updater/1.0"
        "Accept"               = "application/vnd.github+json"
        "X-GitHub-Api-Version" = "2022-11-28"
    }
    if (-not [string]::IsNullOrWhiteSpace($ETag)) {
        $headers["If-None-Match"] = $ETag
    }
    return $headers
}

function Test-RepoAccess {
    param(
        [string]$CheckOwner,
        [string]$CheckRepo,
        [string]$CheckBranch
    )
    $url = "https://api.github.com/repos/$CheckOwner/$CheckRepo/commits/$CheckBranch"
    $headers = Get-GitHubHeaders -ETag ""
    try {
        $resp = Invoke-WebRequest -Uri $url -Headers $headers -UseBasicParsing -TimeoutSec 20
        $json = $resp.Content | ConvertFrom-Json
        return [PSCustomObject]@{
            Ok         = $true
            StatusCode = [int]$resp.StatusCode
            Sha        = [string]$json.sha
            Message    = ""
        }
    } catch [System.Net.WebException] {
        $code = 0
        if ($_.Exception.Response) {
            $code = [int]$_.Exception.Response.StatusCode
        }
        return [PSCustomObject]@{
            Ok         = $false
            StatusCode = $code
            Sha        = ""
            Message    = $_.Exception.Message
        }
    } catch {
        return [PSCustomObject]@{
            Ok         = $false
            StatusCode = 0
            Sha        = ""
            Message    = $_.Exception.Message
        }
    }
}

function Should-IncludeRepoFile {
    param([string]$RelativePath)
    $norm = $RelativePath.Replace('/', '\').TrimStart('\')
    if ([string]::IsNullOrWhiteSpace($norm)) { return $false }

    $parts = $norm.Split('\')
    $top = $parts[0]
    if ($parts.Length -gt 1) {
        foreach ($exDir in $script:ExcludedTopDirs) {
            if ($top -ieq $exDir) { return $false }
        }
    } else {
        foreach ($exFile in $script:ExcludedFiles) {
            if ($top -ieq $exFile) { return $false }
        }
    }
    return $true
}

function Get-TocVersion {
    param([string]$TocPath)
    if (-not (Test-Path -LiteralPath $TocPath)) { return "" }
    try {
        $lines = Get-Content -LiteralPath $TocPath -Encoding UTF8
        foreach ($line in $lines) {
            if ($line -match '^\s*##\s*Version\s*:\s*(.+?)\s*$') {
                return $Matches[1].Trim()
            }
        }
    } catch {
        return ""
    }
    return ""
}

function Resolve-AddonSourceRoot {
    param([Parameter(Mandatory = $true)][string]$RepoRoot)
    $subDir = Join-Path $RepoRoot $script:AddonSubDir
    if (Test-Path -LiteralPath (Join-Path $subDir "PVPAE.toc")) {
        return $subDir
    }
    if (Test-Path -LiteralPath (Join-Path $RepoRoot "PVPAE.toc")) {
        return $RepoRoot
    }
    throw "Downloaded archive is missing '$($script:AddonSubDir)\PVPAE.toc' (and root 'PVPAE.toc') — aborting sync to keep existing addon safe."
}

function Sync-ExtractedFiles {
    param(
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [Parameter(Mandatory = $true)][string]$TargetDir,
        [string[]]$PreviousManagedFiles = @()
    )
    $tocInSource = Join-Path $SourceRoot "PVPAE.toc"
    if (-not (Test-Path -LiteralPath $tocInSource)) {
        throw "Downloaded archive is missing PVPAE.toc — aborting sync to keep existing addon safe."
    }

    if (-not (Test-Path -LiteralPath $TargetDir)) {
        New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
    }

    $sourceRootFull = (Get-Item -LiteralPath $SourceRoot).FullName.TrimEnd('\')
    $newManaged = New-Object System.Collections.Generic.List[string]
    $newManagedSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    $allFiles = Get-ChildItem -LiteralPath $sourceRootFull -Recurse -File -Force
    foreach ($file in $allFiles) {
        $rel = $file.FullName.Substring($sourceRootFull.Length).TrimStart('\')
        if (-not (Should-IncludeRepoFile -RelativePath $rel)) { continue }

        $destPath = Join-Path $TargetDir $rel
        $destParent = Split-Path -Path $destPath -Parent
        if (-not (Test-Path -LiteralPath $destParent)) {
            New-Item -ItemType Directory -Path $destParent -Force | Out-Null
        }

        Copy-Item -LiteralPath $file.FullName -Destination $destPath -Force
        $newManaged.Add($rel)
        [void]$newManagedSet.Add($rel)
    }

    # Remove previously synced files that no longer exist in the new commit
    $removedCount = 0
    $targetFull = (Get-Item -LiteralPath $TargetDir).FullName.TrimEnd('\')
    foreach ($oldRel in @($PreviousManagedFiles)) {
        if ([string]::IsNullOrWhiteSpace($oldRel)) { continue }
        if (-not $newManagedSet.Contains($oldRel)) {
            $oldPath = Join-Path $targetFull $oldRel
            if (Test-Path -LiteralPath $oldPath) {
                Remove-Item -LiteralPath $oldPath -Force -ErrorAction SilentlyContinue
                $removedCount++

                # Prune empty parent subdirectories up to TargetDir (never delete TargetDir)
                $dir = Split-Path -Path $oldPath -Parent
                while ($dir -and ($dir.Length -gt $targetFull.Length) -and $dir.StartsWith($targetFull, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $items = @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)
                    if ($items.Count -eq 0) {
                        Remove-Item -LiteralPath $dir -Force -ErrorAction SilentlyContinue
                        $dir = Split-Path -Path $dir -Parent
                    } else {
                        break
                    }
                }
            }
        }
    }

    $version = Get-TocVersion -TocPath (Join-Path $TargetDir "PVPAE.toc")
    return [PSCustomObject]@{
        ManagedFiles = @($newManaged)
        FilesCopied  = $newManaged.Count
        FilesRemoved = $removedCount
        Version      = $version
    }
}

function Sync-Addon {
    param(
        [Parameter(Mandatory = $true)]$Config,
        [switch]$ForceDownload
    )
    $state = Get-State
    $tocExists = Test-Path -LiteralPath (Join-Path $Config.addonPath "PVPAE.toc")
    $useEtag = if ($tocExists -and -not $ForceDownload) { $state.etag } else { "" }

    $commitUrl = "https://api.github.com/repos/$($Config.owner)/$($Config.repo)/commits/$($Config.branch)"
    $headers = Get-GitHubHeaders -ETag $useEtag

    $remoteSha = ""
    $newEtag = $state.etag
    $commitMsg = ""

    try {
        $resp = Invoke-WebRequest -Uri $commitUrl -Headers $headers -UseBasicParsing -TimeoutSec 25
        if ($resp.Headers["ETag"]) {
            $newEtag = [string]$resp.Headers["ETag"]
        }
        $commitObj = $resp.Content | ConvertFrom-Json
        $remoteSha = [string]$commitObj.sha
        $rawMsg = if ($commitObj.commit -and $commitObj.commit.message) { [string]$commitObj.commit.message } else { "" }
        $commitMsg = ($rawMsg -split "[\r\n]+")[0].Trim()
    } catch [System.Net.WebException] {
        $code = 0
        $rateRemaining = ""
        if ($_.Exception.Response) {
            $code = [int]$_.Exception.Response.StatusCode
            try { $rateRemaining = [string]$_.Exception.Response.Headers["X-RateLimit-Remaining"] } catch {}
        }

        if ($code -eq 304) {
            return [PSCustomObject]@{
                Status   = "NotModified"
                ShortSha = if ($state.lastCommitSha.Length -ge 7) { $state.lastCommitSha.Substring(0, 7) } else { "" }
                Version  = $state.addonVersion
                Message  = "Up to date"
            }
        }

        $errMsg = switch ($code) {
            403 {
                if ($rateRemaining -eq "0") {
                    "GitHub API rate limit reached (403). Will retry automatically."
                } else {
                    "GitHub access forbidden (403) for $($Config.owner)/$($Config.repo)."
                }
            }
            404 { "Repository or branch not found (404): $($Config.owner)/$($Config.repo)@$($Config.branch)." }
            default { "Network/GitHub error (HTTP $code): $($_.Exception.Message)" }
        }
        Write-Log $errMsg "WARN"
        return [PSCustomObject]@{
            Status  = "Error"
            Code    = $code
            Message = $errMsg
        }
    } catch {
        $errMsg = "Unexpected error checking GitHub: $($_.Exception.Message)"
        Write-Log $errMsg "WARN"
        return [PSCustomObject]@{
            Status  = "Error"
            Code    = 0
            Message = $errMsg
        }
    }

    if (-not $ForceDownload -and $tocExists -and ($remoteSha -eq $state.lastCommitSha)) {
        if ($newEtag -ne $state.etag) {
            $state.etag = $newEtag
            Save-State -StateObj $state
        }
        return [PSCustomObject]@{
            Status   = "NotModified"
            ShortSha = if ($remoteSha.Length -ge 7) { $remoteSha.Substring(0, 7) } else { $remoteSha }
            Version  = $state.addonVersion
            Message  = "Up to date"
        }
    }

    # Download & extract zipball pinned to $remoteSha
    $shortSha = if ($remoteSha.Length -ge 7) { $remoteSha.Substring(0, 7) } else { $remoteSha }
    Write-Log "New commit detected ($shortSha): $commitMsg — downloading..." "INFO"

    $tempRoot = Join-Path $env:TEMP ("PVPAE-Updater-" + [Guid]::NewGuid().ToString("N"))
    $zipPath = Join-Path $tempRoot "pvpae.zip"
    $extractDir = Join-Path $tempRoot "extract"

    try {
        New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
        $zipUrl = "https://api.github.com/repos/$($Config.owner)/$($Config.repo)/zipball/$remoteSha"
        $dlHeaders = Get-GitHubHeaders -ETag ""
        Invoke-WebRequest -Uri $zipUrl -Headers $dlHeaders -UseBasicParsing -OutFile $zipPath -TimeoutSec 60

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractDir)

        $repoRoot = Get-ChildItem -LiteralPath $extractDir -Directory | Select-Object -First 1
        if ($null -eq $repoRoot) {
            throw "Extracted zipball did not contain a root folder."
        }

        $addonSourceRoot = Resolve-AddonSourceRoot -RepoRoot $repoRoot.FullName
        $syncRes = Sync-ExtractedFiles -SourceRoot $addonSourceRoot -TargetDir $Config.addonPath -PreviousManagedFiles $state.managedFiles

        $newState = [PSCustomObject]@{
            lastCommitSha     = $remoteSha
            etag              = $newEtag
            lastSyncUtc       = (Get-Date).ToUniversalTime().ToString("o")
            lastCommitMessage = $commitMsg
            addonVersion      = $syncRes.Version
            managedFiles      = @($syncRes.ManagedFiles)
        }
        Save-State -StateObj $newState

        $verLabel = if ($syncRes.Version) { "v$($syncRes.Version) " } else { "" }
        Write-Log "Synced PVPAE $verLabel($shortSha): $($syncRes.FilesCopied) files updated, $($syncRes.FilesRemoved) removed." "OK"

        return [PSCustomObject]@{
            Status       = "Updated"
            Sha          = $remoteSha
            ShortSha     = $shortSha
            Message      = $commitMsg
            Version      = $syncRes.Version
            FilesCopied  = $syncRes.FilesCopied
            FilesRemoved = $syncRes.FilesRemoved
        }
    } catch {
        $errMsg = "Sync failed: $($_.Exception.Message)"
        Write-Log $errMsg "ERROR"
        return [PSCustomObject]@{
            Status  = "Error"
            Code    = 0
            Message = $errMsg
        }
    } finally {
        if (Test-Path -LiteralPath $tempRoot) {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
#endregion

#region Interactive Setup Wizard
function Invoke-SetupWizard {
    Write-Host ""
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host "       PVPAE Auto-Updater Setup         " -ForegroundColor Cyan
    Write-Host "========================================" -ForegroundColor Cyan
    Write-Host ""

    $existing = Get-Config

    $cfgOwner  = if ($existing) { $existing.owner } else { $Owner }
    $cfgRepo   = if ($existing) { $existing.repo } else { $Repo }
    $cfgBranch = if ($existing) { $existing.branch } else { $Branch }

    Write-Host "Select your WoW _forever_ AddOns folder" -ForegroundColor Yellow
    $detected = @(Find-WowAddonPaths)
    $chosenPath = ""

    if ($existing -and -not [string]::IsNullOrWhiteSpace($existing.addonPath)) {
        Write-Host "  Current path: $($existing.addonPath)" -ForegroundColor Gray
    }

    if ($detected.Count -gt 0) {
        Write-Host "  Detected WoW AddOn folder(s):" -ForegroundColor Green
        for ($i = 0; $i -lt $detected.Count; $i++) {
            Write-Host "    [$($i + 1)] $($detected[$i])"
        }
    }
    Write-Host "    [B] Browse for folder..."
    Write-Host "    [M] Enter path manually"

    while ([string]::IsNullOrWhiteSpace($chosenPath)) {
        $defaultHint = if ($existing -and $existing.addonPath) { "Enter to keep current" } elseif ($detected.Count -gt 0) { "Enter for [1]" } else { "B or M" }
        $choice = (Read-Host "  Choice ($defaultHint)").Trim()

        if ([string]::IsNullOrWhiteSpace($choice)) {
            if ($existing -and -not [string]::IsNullOrWhiteSpace($existing.addonPath)) {
                $chosenPath = $existing.addonPath
            } elseif ($detected.Count -gt 0) {
                $chosenPath = $detected[0]
            }
        } elseif ($choice -match '^\d+$') {
            $idx = [int]$choice - 1
            if ($idx -ge 0 -and $idx -lt $detected.Count) {
                $chosenPath = $detected[$idx]
            } else {
                Write-Host "  Invalid selection." -ForegroundColor Red
            }
        } elseif ($choice -ieq "B") {
            $picked = Select-FolderDialog
            if (-not [string]::IsNullOrWhiteSpace($picked)) {
                $chosenPath = Normalize-AddonPath -InputPath $picked
            }
        } elseif ($choice -ieq "M") {
            $manual = Read-Host "  Paste path to Interface\AddOns or Interface\AddOns\PVPAE"
            $chosenPath = Normalize-AddonPath -InputPath $manual
        } else {
            # Allow pasting a path directly
            if ($choice -match '^[A-Za-z]:\\') {
                $chosenPath = Normalize-AddonPath -InputPath $choice
            } else {
                Write-Host "  Please choose a number, B, M, or paste a full path." -ForegroundColor Red
            }
        }
    }
    Write-Host "  -> Target folder: $chosenPath" -ForegroundColor Green

    Save-Config -CfgOwner $cfgOwner -CfgRepo $cfgRepo -CfgBranch $cfgBranch -AddonPath $chosenPath

    Write-Host ""
    Write-Host "Checking GitHub ($cfgOwner/$cfgRepo @ $cfgBranch) and running initial sync..." -ForegroundColor Cyan
    $cfg = Get-Config
    $syncResult = Sync-Addon -Config $cfg -ForceDownload
    if ($syncResult.Status -eq "Updated") {
        Write-Host "PVPAE is synced and ready! ($($syncResult.FilesCopied) files)" -ForegroundColor Green
    } elseif ($syncResult.Status -eq "NotModified") {
        Write-Host "PVPAE is already up to date." -ForegroundColor Green
    } else {
        Write-Host "Initial sync reported an error: $($syncResult.Message)" -ForegroundColor Red
    }

    Write-Host ""
}
#endregion

#region System Tray Mode
function New-TrayIcon {
    Add-Type -AssemblyName System.Drawing
    $bmp = New-Object System.Drawing.Bitmap(16, 16)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)

        # Dark crimson badge with gold border
        $bgBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 138, 24, 34))
        $borderPen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(255, 212, 175, 55), 1.5)
        $g.FillEllipse($bgBrush, 1, 1, 13, 13)
        $g.DrawEllipse($borderPen, 1, 1, 13, 13)

        $font = New-Object System.Drawing.Font("Segoe UI", 8.5, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Point)
        $textBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 250, 232, 170))
        $g.DrawString("P", $font, $textBrush, 2.5, 0.5)

        $bgBrush.Dispose()
        $borderPen.Dispose()
        $font.Dispose()
        $textBrush.Dispose()

        $hIcon = $bmp.GetHicon()
        return [System.Drawing.Icon]::FromHandle($hIcon)
    } finally {
        $g.Dispose()
        $bmp.Dispose()
    }
}

function Set-TrayTooltip {
    param(
        [Parameter(Mandatory = $true)]$NotifyIcon,
        [Parameter(Mandatory = $true)][string]$Text
    )
    # Windows Forms NotifyIcon.Text throws if length > 63
    if ($Text.Length -gt 63) {
        $Text = $Text.Substring(0, 60) + "..."
    }
    $NotifyIcon.Text = $Text
}

function Start-TrayProcess {
    Start-Process -FilePath "powershell.exe" -WindowStyle Hidden -ArgumentList @(
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-File", $PSCommandPath,
        "-Tray"
    )
}

function Start-TrayWatcher {
    $createdNew = $false
    $mutex = New-Object System.Threading.Mutex($true, $script:MutexName, [ref]$createdNew)
    if (-not $createdNew) {
        Write-Log "Another PVPAE Updater tray instance is already running — exiting duplicate." "INFO"
        $mutex.Dispose()
        return
    }

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $cfg = Get-Config
    if ($null -eq $cfg -or [string]::IsNullOrWhiteSpace($cfg.addonPath)) {
        Write-Log "No config found in Tray mode — launching setup." "WARN"
        $mutex.ReleaseMutex()
        $mutex.Dispose()
        Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $PSCommandPath)
        return
    }

    $pollSec = $script:PollIntervalSeconds

    $notifyIcon = New-Object System.Windows.Forms.NotifyIcon
    $notifyIcon.Icon = New-TrayIcon
    Set-TrayTooltip -NotifyIcon $notifyIcon -Text "PVPAE Updater: Starting..."
    $notifyIcon.Visible = $true

    $menu = New-Object System.Windows.Forms.ContextMenuStrip

    $headerItem = New-Object System.Windows.Forms.ToolStripMenuItem("PVPAE Updater")
    $headerItem.Enabled = $false

    $checkNowItem  = New-Object System.Windows.Forms.ToolStripMenuItem("Check for Updates Now")
    $openFolderItem = New-Object System.Windows.Forms.ToolStripMenuItem("Open PVPAE AddOn Folder")
    $openLogItem   = New-Object System.Windows.Forms.ToolStripMenuItem("View Update Log")
    $reconfigItem  = New-Object System.Windows.Forms.ToolStripMenuItem("Reconfigure...")
    $exitItem      = New-Object System.Windows.Forms.ToolStripMenuItem("Exit")

    [void]$menu.Items.Add($headerItem)
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void]$menu.Items.Add($checkNowItem)
    [void]$menu.Items.Add($openFolderItem)
    [void]$menu.Items.Add($openLogItem)
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void]$menu.Items.Add($reconfigItem)
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void]$menu.Items.Add($exitItem)

    $notifyIcon.ContextMenuStrip = $menu

    $script:IsChecking = $false
    $doCheck = {
        param([bool]$Manual)
        if ($script:IsChecking) { return }
        $script:IsChecking = $true
        try {
            $liveCfg = Get-Config
            if ($null -eq $liveCfg) { return }
            Set-TrayTooltip -NotifyIcon $notifyIcon -Text "PVPAE Updater: Checking GitHub..."
            $res = Sync-Addon -Config $liveCfg

            if ($res.Status -eq "Updated") {
                $ver = if ($res.Version) { "v$($res.Version) " } else { "" }
                $headerItem.Text = "PVPAE $ver($($res.ShortSha))"
                Set-TrayTooltip -NotifyIcon $notifyIcon -Text "PVPAE: Updated ($($res.ShortSha))"
                $body = if ($res.Message) { "$($res.Message)`nType /reload in WoW to apply." } else { "Type /reload in WoW to apply." }
                $notifyIcon.ShowBalloonTip(6000, "PVPAE Updated ($($res.ShortSha))", $body, [System.Windows.Forms.ToolTipIcon]::Info)
            } elseif ($res.Status -eq "NotModified") {
                $ver = if ($res.Version) { "v$($res.Version) " } else { "" }
                $shaTag = if ($res.ShortSha) { "($($res.ShortSha))" } else { "" }
                $headerItem.Text = "PVPAE $ver$shaTag".Trim()
                Set-TrayTooltip -NotifyIcon $notifyIcon -Text ("PVPAE: Up to date " + $shaTag).Trim()
                if ($Manual) {
                    $notifyIcon.ShowBalloonTip(3000, "PVPAE Up to Date", "Already on latest commit $shaTag.", [System.Windows.Forms.ToolTipIcon]::Info)
                }
            } else {
                Set-TrayTooltip -NotifyIcon $notifyIcon -Text "PVPAE: Check failed (retrying)"
                if ($Manual) {
                    $notifyIcon.ShowBalloonTip(5000, "PVPAE Update Error", $res.Message, [System.Windows.Forms.ToolTipIcon]::Warning)
                }
            }
        } finally {
            $script:IsChecking = $false
        }
    }

    $checkNowItem.Add_Click({ & $doCheck $true })

    $openFolderItem.Add_Click({
        $liveCfg = Get-Config
        if ($liveCfg -and (Test-Path -LiteralPath $liveCfg.addonPath)) {
            Start-Process explorer.exe -ArgumentList $liveCfg.addonPath
        }
    })

    $openLogItem.Add_Click({
        Ensure-AppDataDir
        if (-not (Test-Path -LiteralPath $script:LogPath)) {
            New-Item -ItemType File -Path $script:LogPath -Force | Out-Null
        }
        Start-Process notepad.exe -ArgumentList $script:LogPath
    })

    $reconfigItem.Add_Click({
        Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $PSCommandPath, "-Configure")
    })

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 1000 # First check 1s after launch

    $script:InitialTickDone = $false
    $timer.Add_Tick({
        if (-not $script:InitialTickDone) {
            $script:InitialTickDone = $true
            $timer.Interval = $pollSec * 1000
        }
        & $doCheck $false
    })

    $exitItem.Add_Click({
        $timer.Stop()
        $timer.Dispose()
        $notifyIcon.Visible = $false
        $notifyIcon.Dispose()
        [System.Windows.Forms.Application]::Exit()
    })

    Write-Log "Tray watcher started (polling every ${pollSec}s)." "INFO"
    $timer.Start()

    try {
        [System.Windows.Forms.Application]::Run()
    } finally {
        $timer.Stop()
        $timer.Dispose()
        $notifyIcon.Visible = $false
        $notifyIcon.Dispose()
        try { $mutex.ReleaseMutex() } catch {}
        $mutex.Dispose()
    }
}
#endregion

#region Console Watch Mode
function Show-WatcherHeader {
    param(
        [Parameter(Mandatory = $true)]$Config,
        [int]$PollSeconds
    )
    try { Clear-Host } catch {}
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "  PVPAE AUTO-UPDATER  " -NoNewline -ForegroundColor Cyan
    Write-Host "[ACTIVE - WATCHING FOR UPDATES]" -ForegroundColor Green
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host "  Repo     : $($Config.owner)/$($Config.repo) ($($Config.branch))" -ForegroundColor Gray
    Write-Host "  Folder   : $($Config.addonPath)" -ForegroundColor Gray
    Write-Host "  Interval : Every ${PollSeconds} seconds" -ForegroundColor Gray
    Write-Host "  Controls : Close this window (or Ctrl+C) to stop" -ForegroundColor DarkGray
    Write-Host "             Press [C] to check now  |  [R] to change folder" -ForegroundColor DarkGray
    Write-Host "============================================================" -ForegroundColor Cyan
    Write-Host ""
}

function Write-LiveStatusLine {
    param(
        [string]$Text,
        [ConsoleColor]$Color = [ConsoleColor]::Green
    )
    $padded = $Text.PadRight(90)
    Write-Host "`r$padded" -NoNewline -ForegroundColor $Color
}

function Start-ConsoleWatcher {
    $createdNew = $false
    $mutex = New-Object System.Threading.Mutex($true, $script:MutexName, [ref]$createdNew)
    if (-not $createdNew) {
        Write-Host ""
        Write-Host "PVPAE Auto-Updater is already running in another window or the System Tray." -ForegroundColor Yellow
        $mutex.Dispose()
        [void](Read-Host "Press Enter to close")
        return
    }

    try {
        $cfg = Get-Config
        if ($null -eq $cfg -or [string]::IsNullOrWhiteSpace($cfg.addonPath)) {
            Invoke-SetupWizard
            $cfg = Get-Config
        }
        $pollSec = $script:PollIntervalSeconds
        try { $Host.UI.RawUI.WindowTitle = "PVPAE Auto-Updater - RUNNING (every ${pollSec}s)" } catch {}

        Show-WatcherHeader -Config $cfg -PollSeconds $pollSec
        Write-Log "Watcher started ($($cfg.owner)/$($cfg.repo)@$($cfg.branch) -> $($cfg.addonPath), every ${pollSec}s)." "INFO"

        while ($true) {
            Write-LiveStatusLine -Text "  [CHECKING] Querying GitHub for updates..." -Color Cyan
            $res = Sync-Addon -Config $cfg
            $lastCheckTime = (Get-Date).ToString("HH:mm:ss")

            $statusLabel = ""
            $statusColor = [ConsoleColor]::Green

            if ($res.Status -eq "Updated") {
                Write-Host ""
                $ver = if ($res.Version) { "v$($res.Version) " } else { "" }
                Write-Host ""
                Write-Host "  [UPDATED] PVPAE $ver($($res.ShortSha)): $($res.Message)" -ForegroundColor Green
                Write-Host "  >>> Type /reload in WoW to load the new version! <<<" -ForegroundColor Cyan
                Write-Host ""
                try { [System.Media.SystemSounds]::Asterisk.Play() } catch {}
                $statusLabel = "Up to date ($ver$($res.ShortSha))".Trim()
                $statusColor = [ConsoleColor]::Green
            } elseif ($res.Status -eq "NotModified") {
                $ver = if ($res.Version) { "v$($res.Version) " } else { "" }
                $shaTag = if ($res.ShortSha) { "$ver- $($res.ShortSha)".TrimStart("- ") } else { "synced" }
                $statusLabel = "Up to date ($shaTag)"
                $statusColor = [ConsoleColor]::Green
            } else {
                Write-Host ""
                $statusLabel = "Check failed (will retry)"
                $statusColor = [ConsoleColor]::Yellow
            }

            $reconfigured = $false
            for ($remaining = $pollSec; $remaining -gt 0; $remaining--) {
                Write-LiveStatusLine -Text "  [LIVE] Watching... $statusLabel | Last check: $lastCheckTime | Next in ${remaining}s" -Color $statusColor

                $checkNow = $false
                try {
                    if ([Console]::KeyAvailable) {
                        $key = [Console]::ReadKey($true)
                        if ($key.Key -eq [ConsoleKey]::C) {
                            $checkNow = $true
                        } elseif ($key.Key -eq [ConsoleKey]::R) {
                            Write-Host ""
                            Invoke-SetupWizard
                            $cfg = Get-Config
                            Show-WatcherHeader -Config $cfg -PollSeconds $pollSec
                            $reconfigured = $true
                            break
                        }
                    }
                } catch {}

                if ($checkNow) { break }
                Start-Sleep -Seconds 1
            }

            if (-not $reconfigured) {
                $cfg = Get-Config
            }
        }
    } finally {
        try { $mutex.ReleaseMutex() } catch {}
        $mutex.Dispose()
    }
}
#endregion

#region Entry Point
if ($MyInvocation.InvocationName -ne '.') {
    if ($LaunchTray) {
        Start-TrayProcess
        exit 0
    }
    if ($Configure) {
        Invoke-SetupWizard
        exit 0
    }
    if ($Tray) {
        Start-TrayWatcher
        exit 0
    }
    if ($Once) {
        $cfg = Get-Config
        if ($null -eq $cfg -or [string]::IsNullOrWhiteSpace($cfg.addonPath)) {
            Write-Log "Not configured yet. Run with -Configure first." "ERROR"
            exit 1
        }
        $res = Sync-Addon -Config $cfg
        if ($res.Status -eq "Error") { exit 1 }
        exit 0
    }

    Start-ConsoleWatcher
}
#endregion
