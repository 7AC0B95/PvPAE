<#
.SYNOPSIS
    Lightweight GitHub watcher and auto-updater for the PVPAE WoW addon.
.DESCRIPTION
    Polls a GitHub repository branch via Git Smart HTTP (info/refs, 0 API quota)
    and syncs pinned archive zipballs into the user's World of Warcraft _forever_\Interface\AddOns\PVPAE folder.
    Zero external dependencies - runs natively on Windows PowerShell 5.1.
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
$ProgressPreference = "SilentlyContinue"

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
$script:AddonSubDir            = "PVPAE"
$script:ConsoleDashboardActive = $false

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

    if (-not $Tray -and -not $LaunchTray -and -not $script:ConsoleDashboardActive) {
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

#region GitHub Sync & File Management
function Get-GitHubHeaders {
    param([string]$ETag = "")
    return @{
        "User-Agent" = "PVPAE-Updater/1.0"
    }
}

function Get-RemoteBranchSha {
    param(
        [Parameter(Mandatory = $true)][string]$CheckOwner,
        [Parameter(Mandatory = $true)][string]$CheckRepo,
        [Parameter(Mandatory = $true)][string]$CheckBranch
    )
    $url = "https://github.com/$CheckOwner/$CheckRepo.git/info/refs?service=git-upload-pack"
    $headers = Get-GitHubHeaders
    try {
        $resp = Invoke-WebRequest -Uri $url -Headers $headers -UseBasicParsing -TimeoutSec 20
        $bodyText = if ($resp.Content -is [byte[]]) {
            [System.Text.Encoding]::UTF8.GetString($resp.Content)
        } else {
            [string]$resp.Content
        }

        $branchEsc = [regex]::Escape($CheckBranch)
        if ($bodyText -match "([0-9a-fA-F]{40})[\s\x00]+refs/heads/$branchEsc(?:\r|\n|\x00|$)") {
            return [PSCustomObject]@{
                Ok         = $true
                StatusCode = [int]$resp.StatusCode
                Sha        = $Matches[1].ToLowerInvariant()
                Message    = ""
            }
        }

        return [PSCustomObject]@{
            Ok         = $false
            StatusCode = [int]$resp.StatusCode
            Sha        = ""
            Message    = "Branch '$CheckBranch' not found in $CheckOwner/$CheckRepo."
        }
    } catch [System.Net.WebException] {
        $code = 0
        if ($_.Exception.Response) {
            $code = [int]$_.Exception.Response.StatusCode
        }
        $msg = switch ($code) {
            403 { "GitHub access forbidden or rate-limited (403) for $CheckOwner/$CheckRepo." }
            404 { "Repository not found (404): $CheckOwner/$CheckRepo." }
            429 { "GitHub rate limit reached (429). Will retry automatically." }
            default { "Network/GitHub error (HTTP $code): $($_.Exception.Message)" }
        }
        return [PSCustomObject]@{
            Ok         = $false
            StatusCode = $code
            Sha        = ""
            Message    = $msg
        }
    } catch {
        return [PSCustomObject]@{
            Ok         = $false
            StatusCode = 0
            Sha        = ""
            Message    = "Unexpected error checking GitHub: $($_.Exception.Message)"
        }
    }
}

function Get-LatestCommitTitle {
    param(
        [string]$CheckOwner,
        [string]$CheckRepo,
        [string]$CheckBranch,
        [string]$TargetSha
    )
    if (-not [string]::IsNullOrWhiteSpace($TargetSha)) {
        try {
            $patchUrl = "https://github.com/$CheckOwner/$CheckRepo/commit/$TargetSha.patch"
            $resp = Invoke-WebRequest -Uri $patchUrl -Headers (Get-GitHubHeaders) -UseBasicParsing -TimeoutSec 10
            $rawPatch = if ($resp.Content -is [byte[]]) {
                [System.Text.Encoding]::UTF8.GetString($resp.Content)
            } else {
                [string]$resp.Content
            }

            $lines = $rawPatch -split "\r?\n"
            $subject = $null
            for ($i = 0; $i -lt $lines.Count; $i++) {
                $line = $lines[$i]
                if ([string]::IsNullOrEmpty($line)) { break }
                if ($null -eq $subject) {
                    if ($line -match '^Subject:\s*(.*)$') {
                        $subject = $Matches[1]
                    }
                } else {
                    if ($line -match '^\s+(.+)$') {
                        $subject = ($subject.TrimEnd() + " " + $Matches[1].Trim())
                    } else {
                        break
                    }
                }
            }

            if ($null -ne $subject) {
                $clean = ($subject -replace '^\[PATCH[^\]]*\]\s*', '').Trim()
                if (-not [string]::IsNullOrWhiteSpace($clean)) {
                    return $clean
                }
            }
        } catch {}
    }

    # Strict Atom fallback: only match the exact TargetSha (never fall back to a different commit)
    try {
        if ([string]::IsNullOrWhiteSpace($TargetSha)) { return "" }
        $url = "https://github.com/$CheckOwner/$CheckRepo/commits/$CheckBranch.atom"
        $resp = Invoke-WebRequest -Uri $url -Headers (Get-GitHubHeaders) -UseBasicParsing -TimeoutSec 10
        $raw = if ($resp.Content -is [byte[]]) {
            [System.Text.Encoding]::UTF8.GetString($resp.Content)
        } else {
            [string]$resp.Content
        }
        [xml]$feed = $raw
        $entries = @($feed.feed.entry)
        $matched = $entries | Where-Object { ([string]$_.id) -match "/$TargetSha$" } | Select-Object -First 1
        if ($null -eq $matched) { return "" }

        $title = [string]$matched.title
        $firstLine = ($title -split "[\r\n]+" | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" } | Select-Object -First 1)
        if ($firstLine) { return [string]$firstLine }
    } catch {}

    return ""
}

function Test-RepoAccess {
    param(
        [string]$CheckOwner,
        [string]$CheckRepo,
        [string]$CheckBranch
    )
    return (Get-RemoteBranchSha -CheckOwner $CheckOwner -CheckRepo $CheckRepo -CheckBranch $CheckBranch)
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
    throw "Downloaded archive is missing '$($script:AddonSubDir)\PVPAE.toc' (and root 'PVPAE.toc') - aborting sync to keep existing addon safe."
}

function Sync-ExtractedFiles {
    param(
        [Parameter(Mandatory = $true)][string]$SourceRoot,
        [Parameter(Mandatory = $true)][string]$TargetDir,
        [string[]]$PreviousManagedFiles = @()
    )
    $tocInSource = Join-Path $SourceRoot "PVPAE.toc"
    if (-not (Test-Path -LiteralPath $tocInSource)) {
        throw "Downloaded archive is missing PVPAE.toc - aborting sync to keep existing addon safe."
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
        [switch]$ForceDownload,
        [scriptblock]$OnStatus = $null
    )
    $state = Get-State
    $tocExists = Test-Path -LiteralPath (Join-Path $Config.addonPath "PVPAE.toc")

    $refRes = Get-RemoteBranchSha -CheckOwner $Config.owner -CheckRepo $Config.repo -CheckBranch $Config.branch
    if (-not $refRes.Ok) {
        Write-Log $refRes.Message "WARN"
        return [PSCustomObject]@{
            Status  = "Error"
            Code    = $refRes.StatusCode
            Message = $refRes.Message
        }
    }

    $remoteSha = $refRes.Sha
    if (-not $ForceDownload -and $tocExists -and ($remoteSha -eq $state.lastCommitSha)) {
        return [PSCustomObject]@{
            Status   = "NotModified"
            ShortSha = if ($remoteSha.Length -ge 7) { $remoteSha.Substring(0, 7) } else { $remoteSha }
            Version  = $state.addonVersion
            Message  = "Up to date"
        }
    }

    # Download & extract pinned archive for $remoteSha
    $shortSha = if ($remoteSha.Length -ge 7) { $remoteSha.Substring(0, 7) } else { $remoteSha }
    $commitMsg = Get-LatestCommitTitle -CheckOwner $Config.owner -CheckRepo $Config.repo -CheckBranch $Config.branch -TargetSha $remoteSha
    Write-Log "New commit detected ($shortSha): $commitMsg - downloading..." "INFO"
    if ($null -ne $OnStatus) {
        try { & $OnStatus "Downloading" } catch {}
    }

    $tempRoot = Join-Path $env:TEMP ("PVPAE-Updater-" + [Guid]::NewGuid().ToString("N"))
    $zipPath = Join-Path $tempRoot "pvpae.zip"
    $extractDir = Join-Path $tempRoot "extract"

    try {
        New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
        $zipUrl = "https://github.com/$($Config.owner)/$($Config.repo)/archive/$remoteSha.zip"
        $dlHeaders = Get-GitHubHeaders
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
            etag              = ""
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
    $g = $script:Glyph
    $bar = ([string]$g.BoxH) * 42
    Write-Host ""
    Write-Host "  $($g.BoxTL)${bar}$($g.BoxTR)" -ForegroundColor DarkCyan
    Write-Host "  $($g.BoxV)     " -NoNewline -ForegroundColor DarkCyan
    Write-Host "PVPAE Watcher  $($g.MidDot)  Folder Setup" -NoNewline -ForegroundColor Yellow
    Write-Host "      $($g.BoxV)" -ForegroundColor DarkCyan
    Write-Host "  $($g.BoxBL)${bar}$($g.BoxBR)" -ForegroundColor DarkCyan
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
    Write-Host "Running initial PVPAE sync..." -ForegroundColor Cyan
    $cfg = Get-Config
    $prevDash = $script:ConsoleDashboardActive
    $script:ConsoleDashboardActive = $true
    try {
        $syncResult = Sync-Addon -Config $cfg -ForceDownload
    } finally {
        $script:ConsoleDashboardActive = $prevDash
    }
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
        Write-Log "Another PVPAE Updater tray instance is already running - exiting duplicate." "INFO"
        $mutex.Dispose()
        return
    }

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $cfg = Get-Config
    if ($null -eq $cfg -or [string]::IsNullOrWhiteSpace($cfg.addonPath)) {
        Write-Log "No config found in Tray mode - launching setup." "WARN"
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
function Enable-ConsoleVT {
    if (-not ("PvpaeConsoleVT" -as [type])) {
        try {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class PvpaeConsoleVT {
    private const int STD_OUTPUT_HANDLE = -11;
    private const uint ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004;
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GetStdHandle(int nStdHandle);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
    public static bool Enable() {
        try {
            IntPtr h = GetStdHandle(STD_OUTPUT_HANDLE);
            uint mode;
            if (!GetConsoleMode(h, out mode)) return false;
            if ((mode & ENABLE_VIRTUAL_TERMINAL_PROCESSING) != 0) return true;
            return SetConsoleMode(h, mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
        } catch {
            return false;
        }
    }
}
"@ -ErrorAction Stop
        } catch {
            return $false
        }
    }
    try {
        return [PvpaeConsoleVT]::Enable()
    } catch {
        return $false
    }
}

function Get-AnsiFg {
    param([int]$R, [int]$G, [int]$B)
    return ([char]27) + "[38;2;$R;$G;${B}m"
}

function Get-AnsiBg {
    param([int]$R, [int]$G, [int]$B)
    return ([char]27) + "[48;2;$R;$G;${B}m"
}

function Get-AnsiReset {
    return ([char]27) + "[0m"
}

function Get-AnsiDefaultBg {
    return ([char]27) + "[49m"
}

$script:Glyph = @{
    UpperHalf    = [char]0x2580
    LowerHalf    = [char]0x2584
    FullBlock    = [char]0x2588
    ShadeDark    = [char]0x2593
    ShadeLight   = [char]0x2591
    BoxTL        = [char]0x250C
    BoxTR        = [char]0x2510
    BoxBL        = [char]0x2514
    BoxBR        = [char]0x2518
    BoxH         = [char]0x2500
    BoxV         = [char]0x2502
    DblTL        = [char]0x2554
    DblTR        = [char]0x2557
    DblBL        = [char]0x255A
    DblBR        = [char]0x255D
    DblH         = [char]0x2550
    DblV         = [char]0x2551
    DotFull      = [char]0x25CF
    DotEmpty     = [char]0x25CB
    Diamond      = [char]0x25C6
    DiamondEmpty = [char]0x25C7
    TriUp        = [char]0x25B2
    TriRight     = [char]0x25BA
    MidDot       = [char]0x00B7
    Deg          = [char]0x00B0
}

$script:EmblemGrid = @(
    ".................G.................",
    "................GGG................",
    "..............GGGGGGG..............",
    "...........GGGGGGGGGGGGG...........",
    ".........GGGGGGGGGGGGGGGGG.........",
    ".......GGGGGTTTTTTTTTTTGGGGG.......",
    "....GGGGGGTTTTTTTTTTTTTTTGGGGGG....",
    "....GGGGTTTTTTTTTTTTTTTTTTTGGGG....",
    "....GGGTTTTTTTTTTTTTTTTTTTTTGGG....",
    "...GGGTTWWWWWTTTTTTTTTWWWWWTTGGG...",
    "...GGGTTTWWWWTTTTTTTTTWWWWTTTGGG...",
    "..GGGTTTTWWWWTTTTWTTTTWWWWTTCCCCTT.",
    "..GGGTTTTWWWWTTTTWTTTTWWWTCCCCCCCT.",
    "..TTTTTTTWWWWTTTWWWTCWWWWCCTTTTCCCT",
    ".TCCCCCCTTWWWTTTWWWCCWWWWTTTTTTTCCT",
    "TCCCTTTTTTWWWWTTWWWCTWWWWTTTTTTTCCT",
    "TCCTTTTTTTWWWWCTWWWTTWWWTTCTTTTCCC.",
    "TCCTTTTTTTTWWWCWWWWWTWWWTTTCCCCCTT.",
    "TCCCCCCCCCTWWWTWWWWWWWWWTTTTTTTTGG.",
    ".TCCCCCCCCTWWWWWWTWWWWWWTTTTTTGGG..",
    "..TTTTTTTTTWWWWWWTWWWWWWTTTTTGGG...",
    "...GGGTTTTTWWWWWTTTWWWWWTTTTTGGG...",
    "....GGTTTTTWWWWWTTTWWWWWTTTTTGG....",
    "....GGGTTTTWWWWWTTTWWWWWTTTTGGG....",
    "....GGGTTTWWWWWWTTTWWWWWWTTTGGG....",
    "....GGGGGGTTTTTTTTTTTTTTTGGGGGG....",
    ".......GGGGGTTTTTTTTTTTGGGGG.......",
    ".........GGGGGGGGGGGGGGGGG.........",
    "...........GGGGGGGGGGGGG...........",
    "..............GGGGGGG..............",
    "................GGG................",
    ".................G................."
)

$script:FlavorQuips = @(
    "Eyes peeled. Keep your partner close.",
    "No mercy on the road. Watch your back.",
    "Honor is earned in the contested zones.",
    "Trust your wingman. Call the target.",
    "Victory favors the prepared duo.",
    "Scan the horizon. Stay sharp out there."
)

function Lerp-Rgb {
    param(
        [int[]]$A,
        [int[]]$B,
        [double]$T
    )
    if ($T -le 0) { return $A }
    if ($T -ge 1) { return $B }
    return @(
        [int][Math]::Round($A[0] + ($B[0] - $A[0]) * $T),
        [int][Math]::Round($A[1] + ($B[1] - $A[1]) * $T),
        [int][Math]::Round($A[2] + ($B[2] - $A[2]) * $T)
    )
}

function Build-EmblemFrames {
    $grid = $script:EmblemGrid
    $h = $grid.Count
    $w = $grid[0].Length
    $termRows = [int]($h / 2)

    # Precompute figure-8 phase [0..1) for every 'C' pixel
    $cPhase = @{}
    $twoPi = 2.0 * [Math]::PI
    for ($y = 0; $y -lt $h; $y++) {
        $row = $grid[$y]
        for ($x = 0; $x -lt $w; $x++) {
            if ($row[$x] -eq 'C') {
                if ($x -lt 17) {
                    $ang = [Math]::Atan2(($y - 16.5), ($x - 5.5))
                    if ($ang -lt 0) { $ang += $twoPi }
                    $cPhase["$x,$y"] = ($ang / $twoPi) * 0.5
                } else {
                    $ang = [Math]::Atan2(($y - 14.5), ($x - 28.5))
                    if ($ang -lt 0) { $ang += $twoPi }
                    $cPhase["$x,$y"] = 0.5 + ($ang / $twoPi) * 0.5
                }
            }
        }
    }

    # Ambient sparks in guaranteed '.' corner cells
    $sparks = @(
        @{ tr = 1;  col = 3;  off = 0.00 },
        @{ tr = 1;  col = 31; off = 0.35 },
        @{ tr = 2;  col = 33; off = 0.70 },
        @{ tr = 3;  col = 1;  off = 0.15 },
        @{ tr = 13; col = 2;  off = 0.55 },
        @{ tr = 14; col = 32; off = 0.85 },
        @{ tr = 15; col = 6;  off = 0.25 },
        @{ tr = 15; col = 29; off = 0.65 }
    )
    $sparkMap = @{}
    foreach ($sp in $sparks) {
        $sparkMap["$($sp.tr),$($sp.col)"] = $sp.off
    }

    $stateCounts = [ordered]@{
        "Idle"     = 24
        "Checking" = 12
        "Updated"  = 16
        "Error"    = 12
    }

    $esc = [char]27
    $rst = "${esc}[0m"
    $defBg = "${esc}[49m"
    $chTop = $script:Glyph.UpperHalf
    $chBot = $script:Glyph.LowerHalf
    $chFull = $script:Glyph.FullBlock
    $chSpark1 = $script:Glyph.MidDot
    $chSpark2 = "+"
    $chSpark3 = $script:Glyph.Deg

    $result = @{}

    foreach ($stateName in $stateCounts.Keys) {
        $frameCount = $stateCounts[$stateName]
        $frames = New-Object System.Collections.Generic.List[object]

        for ($f = 0; $f -lt $frameCount; $f++) {
            $phase = $f / [double]$frameCount
            $rows = New-Object string[] $termRows

            for ($tr = 0; $tr -lt $termRows; $tr++) {
                $yTop = $tr * 2
                $yBot = $yTop + 1
                $rTopStr = $grid[$yTop]
                $rBotStr = $grid[$yBot]

                $sb = New-Object System.Text.StringBuilder
                $curFg = ""
                $curBg = ""

                for ($x = 0; $x -lt $w; $x++) {
                    $cTop = $rTopStr[$x]
                    $cBot = $rBotStr[$x]

                    if ($cTop -eq '.' -and $cBot -eq '.') {
                        if ($curBg -ne "") {
                            [void]$sb.Append($defBg)
                            $curBg = ""
                        }
                        $spKey = "$tr,$x"
                        if ($sparkMap.ContainsKey($spKey)) {
                            $spWave = [Math]::Sin(($phase + $sparkMap[$spKey]) * $twoPi)
                            if ($spWave -gt 0.72) {
                                $spChar = if ($spWave -gt 0.90) { $chSpark3 } elseif ($spWave -gt 0.81) { $chSpark2 } else { $chSpark1 }
                                $spCol = switch ($stateName) {
                                    "Checking" { "110;245;255" }
                                    "Updated"  { "120;245;175" }
                                    "Error"    { "255;188;86" }
                                    default    { "190;175;140" }
                                }
                                if ($curFg -ne $spCol) {
                                    [void]$sb.Append("${esc}[38;2;${spCol}m")
                                    $curFg = $spCol
                                }
                                [void]$sb.Append($spChar)
                                continue
                            }
                        }
                        [void]$sb.Append(' ')
                        continue
                    }

                    # Compute RGB for non-empty pixel(s)
                    $rgbTop = $null
                    $rgbBot = $null

                    for ($slot = 0; $slot -lt 2; $slot++) {
                        $ch = if ($slot -eq 0) { $cTop } else { $cBot }
                        if ($ch -eq '.') { continue }
                        $py = if ($slot -eq 0) { $yTop } else { $yBot }

                        $rgb = switch ($ch) {
                            'G' {
                                $base = @(194, 170, 134)
                                # Subtle top-left bevel highlight
                                $bevel = (($w - $x) + ($h - $py)) / [double]($w + $h)
                                $bR = [int]($base[0] + ($bevel - 0.5) * 26)
                                $bG = [int]($base[1] + ($bevel - 0.5) * 22)
                                $bB = [int]($base[2] + ($bevel - 0.5) * 18)
                                $cur = @($bR, $bG, $bB)
                                if ($stateName -eq "Idle" -or $stateName -eq "Updated") {
                                    $glintPos = if ($stateName -eq "Updated") { ($phase * 2.0) % 1.0 } elseif ($phase -lt 0.55) { $phase / 0.55 } else { -1.0 }
                                    if ($glintPos -ge 0.0) {
                                        $diag = ($x + $py * 0.65) / 56.0
                                        $dist = [Math]::Abs($diag - $glintPos)
                                        if ($dist -lt 0.10) {
                                            $gT = (1.0 - ($dist / 0.10)) * 0.65
                                            $cur = Lerp-Rgb $cur @(242, 224, 186) $gT
                                        }
                                    }
                                }
                                $cur
                            }
                            'W' {
                                $cur = @(216, 192, 152)
                                if ($stateName -eq "Idle" -or $stateName -eq "Updated") {
                                    $glintPos = if ($stateName -eq "Updated") { ($phase * 2.0) % 1.0 } elseif ($phase -lt 0.55) { $phase / 0.55 } else { -1.0 }
                                    if ($glintPos -ge 0.0) {
                                        $diag = ($x + $py * 0.65) / 56.0
                                        $dist = [Math]::Abs($diag - $glintPos)
                                        if ($dist -lt 0.11) {
                                            $gT = 1.0 - ($dist / 0.11)
                                            $cur = Lerp-Rgb $cur @(255, 245, 210) $gT
                                        }
                                    }
                                }
                                $cur
                            }
                            'T' {
                                $dx = ($x - 17.0) / 14.0
                                $dy = ($py - 16.0) / 13.0
                                $r2 = $dx * $dx + $dy * $dy
                                $rad = [Math]::Max(0.0, 1.0 - $r2)
                                $tBase = @(
                                    [int](0 + $rad * 14),
                                    [int](98 + $rad * 32),
                                    [int](132 + $rad * 34)
                                )
                                if ($stateName -eq "Checking") {
                                    $pulse = 0.5 + 0.5 * [Math]::Sin($phase * $twoPi)
                                    $tBase = Lerp-Rgb $tBase @(22, 148, 186) ($pulse * 0.35)
                                }
                                $tBase
                            }
                            'C' {
                                $cur = @(252, 238, 214)
                                $cp = $cPhase["$x,$py"]
                                $diff = [Math]::Abs($cp - $phase)
                                if ($diff -gt 0.5) { $diff = 1.0 - $diff }
                                $cometWidth = 0.14
                                if ($diff -lt $cometWidth) {
                                    $intensity = 0.5 * (1.0 + [Math]::Cos(($diff / $cometWidth) * [Math]::PI))
                                    $target = switch ($stateName) {
                                        "Checking" { @(120, 248, 255) }
                                        "Updated"  { @(115, 248, 175) }
                                        "Error"    { @(255, 188, 86) }
                                        default    { @(255, 252, 242) }
                                    }
                                    $cur = Lerp-Rgb $cur $target $intensity
                                } elseif ($stateName -eq "Checking") {
                                    $cur = Lerp-Rgb $cur @(180, 240, 250) 0.25
                                }
                                $cur
                            }
                        }

                        if ($slot -eq 0) { $rgbTop = $rgb } else { $rgbBot = $rgb }
                    }

                    if ($null -ne $rgbTop -and $null -eq $rgbBot) {
                        $fgKey = "$($rgbTop[0]);$($rgbTop[1]);$($rgbTop[2])"
                        if ($curBg -ne "") { [void]$sb.Append($defBg); $curBg = "" }
                        if ($curFg -ne $fgKey) { [void]$sb.Append("${esc}[38;2;${fgKey}m"); $curFg = $fgKey }
                        [void]$sb.Append($chTop)
                    } elseif ($null -eq $rgbTop -and $null -ne $rgbBot) {
                        $fgKey = "$($rgbBot[0]);$($rgbBot[1]);$($rgbBot[2])"
                        if ($curBg -ne "") { [void]$sb.Append($defBg); $curBg = "" }
                        if ($curFg -ne $fgKey) { [void]$sb.Append("${esc}[38;2;${fgKey}m"); $curFg = $fgKey }
                        [void]$sb.Append($chBot)
                    } else {
                        $fgKey = "$($rgbTop[0]);$($rgbTop[1]);$($rgbTop[2])"
                        $bgKey = "$($rgbBot[0]);$($rgbBot[1]);$($rgbBot[2])"
                        if ($fgKey -eq $bgKey) {
                            if ($curBg -ne "") { [void]$sb.Append($defBg); $curBg = "" }
                            if ($curFg -ne $fgKey) { [void]$sb.Append("${esc}[38;2;${fgKey}m"); $curFg = $fgKey }
                            [void]$sb.Append($chFull)
                        } else {
                            if ($curFg -ne $fgKey) { [void]$sb.Append("${esc}[38;2;${fgKey}m"); $curFg = $fgKey }
                            if ($curBg -ne $bgKey) { [void]$sb.Append("${esc}[48;2;${bgKey}m"); $curBg = $bgKey }
                            [void]$sb.Append($chTop)
                        }
                    }
                }

                [void]$sb.Append($rst)
                $rows[$tr] = $sb.ToString()
            }

            [void]$frames.Add($rows)
        }

        $result[$stateName] = $frames.ToArray()
    }

    return $result
}

function Build-PlainEmblemRows {
    $grid = $script:EmblemGrid
    $h = $grid.Count
    $w = $grid[0].Length
    $termRows = [int]($h / 2)
    $rows = New-Object string[] $termRows

    for ($tr = 0; $tr -lt $termRows; $tr++) {
        $rTop = $grid[$tr * 2]
        $rBot = $grid[$tr * 2 + 1]
        $sb = New-Object System.Text.StringBuilder
        for ($x = 0; $x -lt $w; $x++) {
            $c = if ($rTop[$x] -ne '.') { $rTop[$x] } else { $rBot[$x] }
            switch ($c) {
                'W' { [void]$sb.Append('W') }
                'C' { [void]$sb.Append('~') }
                'G' { [void]$sb.Append('#') }
                'T' { [void]$sb.Append('.') }
                default { [void]$sb.Append(' ') }
            }
        }
        $rows[$tr] = $sb.ToString()
    }
    return $rows
}

function Build-WordmarkRows {
    param([bool]$UseVT)

    $b  = [string]$script:Glyph.FullBlock
    $tr = [string]$script:Glyph.DblTR
    $tl = [string]$script:Glyph.DblTL
    $hz = [string]$script:Glyph.DblH
    $vt = [string]$script:Glyph.DblV
    $bl = [string]$script:Glyph.DblBL
    $br = [string]$script:Glyph.DblBR

    # 6-row PVPAE block wordmark (43 visible chars wide)
    $rawRows = @(
        "$b$b$b$b$b$b$tr $b$b$tr   $b$b$tr $b$b$b$b$b$b$tr  $b$b$b$b$b$tr  $b$b$b$b$b$b$b$tr",
        "$b$b$tl$hz$hz$b$b$tr$b$b$vt   $b$b$vt $b$b$tl$hz$hz$b$b$tr$b$b$tl$hz$hz$b$b$tr$b$b$tl$hz$hz$hz$hz$br",
        "$b$b$b$b$b$b$tl$br$b$b$vt   $b$b$vt $b$b$b$b$b$b$tl$br$b$b$b$b$b$b$b$vt$b$b$b$b$b$tr  ",
        "$b$b$tl$hz$hz$hz$br $bl$b$b$tr $b$b$tl$br $b$b$tl$hz$hz$hz$br $b$b$tl$hz$hz$b$b$vt$b$b$tl$hz$hz$br  ",
        "$b$b$vt      $bl$b$b$b$b$tl$br  $b$b$vt     $b$b$vt  $b$b$vt$b$b$b$b$b$b$b$tr",
        "$bl$hz$br       $bl$hz$hz$hz$br   $bl$hz$br     $bl$hz$br  $bl$hz$br$bl$hz$hz$hz$hz$hz$hz$br"
    )

    if (-not $UseVT) {
        return $rawRows
    }

    $goldGrad = @(
        @(244, 214, 146),
        @(234, 200, 132),
        @(222, 185, 118),
        @(208, 170, 106),
        @(194, 156, 94),
        @(178, 140, 82)
    )
    $esc = [char]27
    $rst = "${esc}[0m"
    $tealFg = "${esc}[38;2;20;137;168m"

    $styled = New-Object string[] $rawRows.Count
    for ($i = 0; $i -lt $rawRows.Count; $i++) {
        $g = $goldGrad[$i]
        $goldFg = "${esc}[38;2;$($g[0]);$($g[1]);$($g[2])m"
        $line = $rawRows[$i].PadRight(45)
        $sb = New-Object System.Text.StringBuilder
        $mode = ""
        for ($c = 0; $c -lt $line.Length; $c++) {
            $ch = $line[$c]
            if ($ch -eq $script:Glyph.FullBlock) {
                if ($mode -ne "G") { [void]$sb.Append($goldFg); $mode = "G" }
                [void]$sb.Append($ch)
            } elseif ($ch -eq ' ') {
                [void]$sb.Append(' ')
            } else {
                if ($mode -ne "T") { [void]$sb.Append($tealFg); $mode = "T" }
                [void]$sb.Append($ch)
            }
        }
        [void]$sb.Append($rst)
        $styled[$i] = $sb.ToString()
    }
    return $styled
}

function Format-PanelCardRow {
    param(
        [string]$PlainContent,
        [string]$StyledContent,
        [int]$InnerWidth = 41,
        [bool]$UseVT = $true
    )
    $padLen = [Math]::Max(0, $InnerWidth - $PlainContent.Length)
    $pad = " " * $padLen
    $v = [string]$script:Glyph.BoxV
    if (-not $UseVT) {
        return ("$v " + $PlainContent + $pad + " $v").PadRight(45)
    }
    $esc = [char]27
    $rst = "${esc}[0m"
    $borderFg = "${esc}[38;2;56;96;112m"
    return "${borderFg}${v}${rst} ${StyledContent}${pad} ${borderFg}${v}${rst}"
}

function Build-DashboardPanel {
    param(
        [string[]]$WordmarkRows,
        [ValidateSet("Idle", "Checking", "Downloading", "Updated", "Error")]
        [string]$State,
        [int]$RemainingSeconds,
        [int]$TotalSeconds,
        [int]$FrameIdx,
        [string]$SessionUpdateNote,
        [int]$QuipIdx,
        [bool]$UseVT = $true,
        [string]$ErrorDetail = "Connection hiccup"
    )
    $g = $script:Glyph
    $esc = [char]27
    $rst = "${esc}[0m"

    $cTeal   = if ($UseVT) { "${esc}[38;2;32;152;184m" } else { "" }
    $cMuted  = if ($UseVT) { "${esc}[38;2;130;142;158m" } else { "" }
    $cDim    = if ($UseVT) { "${esc}[38;2;92;104;120m" } else { "" }
    $cBorder = if ($UseVT) { "${esc}[38;2;56;96;112m" } else { "" }
    $cGold   = if ($UseVT) { "${esc}[38;2;228;194;118m" } else { "" }
    $cBrightGold = if ($UseVT) { "${esc}[38;2;252;226;148m" } else { "" }
    $cGreen  = if ($UseVT) { "${esc}[38;2;76;214;132m" } else { "" }
    $cCyan   = if ($UseVT) { "${esc}[38;2;102;236;255m" } else { "" }
    $cAmber  = if ($UseVT) { "${esc}[38;2;248;180;72m" } else { "" }
    $cSilver = if ($UseVT) { "${esc}[38;2;214;222;232m" } else { "" }
    $cTrack  = if ($UseVT) { "${esc}[38;2;48;60;74m" } else { "" }

    $rows = New-Object string[] 16
    for ($i = 0; $i -lt 6; $i++) {
        $rows[$i] = $WordmarkRows[$i]
    }

    # Row 6: Subtitle
    $subPlain = "WoW: Forever  $($g.MidDot)  Addon Auto-Updater"
    if ($UseVT) {
        $rows[6] = "${cTeal}WoW: Forever${rst}  ${cDim}$($g.MidDot)${rst}  ${cMuted}Addon Auto-Updater${rst}" + (" " * [Math]::Max(0, 45 - $subPlain.Length))
    } else {
        $rows[6] = $subPlain.PadRight(45)
    }

    # Row 7: Spacer
    $rows[7] = " " * 45

    # Row 8 & 11: Status Card borders (45 cols wide, flush with panel & bottom box)
    $hBar = ([string]$g.BoxH) * 43
    if ($UseVT) {
        $rows[8]  = "${cBorder}$($g.BoxTL)${hBar}$($g.BoxTR)${rst}"
        $rows[11] = "${cBorder}$($g.BoxBL)${hBar}$($g.BoxBR)${rst}"
    } else {
        $rows[8]  = "$($g.BoxTL)${hBar}$($g.BoxTR)"
        $rows[11] = "$($g.BoxBL)${hBar}$($g.BoxBR)"
    }

    # Row 9: Status line inside card (39 inner cols)
    $spinGlyphs = @([string]$g.Diamond, [string]$g.DiamondEmpty, "+", [string]$g.MidDot)
    switch ($State) {
        "Idle" {
            $dot = if (($FrameIdx % 12) -lt 8) { [string]$g.DotFull } else { [string]$g.DotEmpty }
            $plain = "$dot LIVE $($g.MidDot) Up to date"
            $styled = "${cGreen}${dot} LIVE${rst} ${cDim}$($g.MidDot)${rst} ${cSilver}Up to date${rst}"
        }
        "Checking" {
            $sp = $spinGlyphs[$FrameIdx % $spinGlyphs.Count]
            $plain = "$sp CHECKING $($g.MidDot) Checking GitHub..."
            $styled = "${cCyan}${sp} CHECKING${rst} ${cDim}$($g.MidDot)${rst} ${cSilver}Checking GitHub...${rst}"
        }
        "Downloading" {
            $sp = [string]$g.TriRight
            $plain = "$sp SYNCING $($g.MidDot) Installing update..."
            $styled = "${cBrightGold}${sp} SYNCING${rst} ${cDim}$($g.MidDot)${rst} ${cSilver}Installing update...${rst}"
        }
        "Updated" {
            $sp = [string]$g.TriRight
            $plain = "$sp UPDATED $($g.MidDot) Update installed!"
            $styled = "${cBrightGold}${sp} UPDATED${rst} ${cDim}$($g.MidDot)${rst} ${cGreen}Update installed!${rst}"
        }
        "Error" {
            $sp = [string]$g.TriUp
            $errText = if ([string]::IsNullOrWhiteSpace($ErrorDetail)) { "Connection hiccup" } else { $ErrorDetail }
            if ($errText.Length -gt 26) { $errText = $errText.Substring(0, 26) }
            $plain = "$sp RETRYING $($g.MidDot) $errText"
            $styled = "${cAmber}${sp} RETRYING${rst} ${cDim}$($g.MidDot)${rst} ${cSilver}${errText}${rst}"
        }
    }
    $rows[9] = Format-PanelCardRow -PlainContent $plain -StyledContent $styled -InnerWidth 41 -UseVT $UseVT

    # Row 10: Countdown / Activity bar inside card (41 inner cols)
    $barW = 20
    if ($State -eq "Updated") {
        $plain10 = "Type /reload in WoW to apply!"
        $styled10 = "${cBrightGold}Type /reload in WoW to apply!${rst}"
        $rows[10] = Format-PanelCardRow -PlainContent $plain10 -StyledContent $styled10 -InnerWidth 41 -UseVT $UseVT
    } elseif ($State -eq "Checking" -or $State -eq "Downloading") {
        $pos = $FrameIdx % $barW
        $barPlain = ""
        $barStyled = ""
        for ($i = 0; $i -lt $barW; $i++) {
            $d = [Math]::Abs($i - $pos)
            if ($d -le 1) {
                $barPlain += [string]$g.FullBlock
                $barStyled += if ($State -eq "Downloading") { "${cBrightGold}$($g.FullBlock)" } else { "${cCyan}$($g.FullBlock)" }
            } elseif ($d -eq 2) {
                $barPlain += [string]$g.ShadeDark
                $barStyled += if ($State -eq "Downloading") { "${cGold}$($g.ShadeDark)" } else { "${cTeal}$($g.ShadeDark)" }
            } else {
                $barPlain += [string]$g.ShadeLight
                $barStyled += "${cTrack}$($g.ShadeLight)"
            }
        }
        $plain10 = "Syncing     ${barPlain}  ..."
        $styled10 = "${cMuted}Syncing${rst}     ${barStyled}${rst}  ${cDim}...${rst}"
        $rows[10] = Format-PanelCardRow -PlainContent $plain10 -StyledContent $styled10 -InnerWidth 41 -UseVT $UseVT
    } else {
        $safeTotal = [Math]::Max(1, $TotalSeconds)
        $rem = [Math]::Max(0, [Math]::Min($safeTotal, $RemainingSeconds))
        $filled = [int][Math]::Round((($safeTotal - $rem) / [double]$safeTotal) * $barW)
        if ($filled -lt 0) { $filled = 0 }
        if ($filled -gt $barW) { $filled = $barW }

        $barPlain = (([string]$g.FullBlock) * $filled) + (([string]$g.ShadeLight) * ($barW - $filled))
        $barStyled = ""
        if ($UseVT) {
            for ($i = 0; $i -lt $barW; $i++) {
                if ($i -lt $filled) {
                    $t = $i / [double][Math]::Max(1, $barW - 1)
                    $rgb = Lerp-Rgb @(0, 128, 162) @(232, 198, 120) $t
                    $barStyled += "${esc}[38;2;$($rgb[0]);$($rgb[1]);$($rgb[2])m$($g.FullBlock)"
                } else {
                    $barStyled += "${cTrack}$($g.ShadeLight)"
                }
            }
            $barStyled += $rst
        } else {
            $barStyled = $barPlain
        }

        $secStr = ("{0}s" -f $rem).PadLeft(3)
        $plain10 = "Next check  ${barPlain} ${secStr}"
        $styled10 = "${cMuted}Next check${rst}  ${barStyled} ${cSilver}${secStr}${rst}"
        $rows[10] = Format-PanelCardRow -PlainContent $plain10 -StyledContent $styled10 -InnerWidth 41 -UseVT $UseVT
    }

    # Rows 12-13: Spacer + Rotating Flavor Quip
    $rows[12] = " " * 45
    $quips = $script:FlavorQuips
    $qText = $quips[$QuipIdx % $quips.Count]
    if ($qText.Length -gt 45) { $qText = $qText.Substring(0, 45) }
    if ($UseVT) {
        $rows[13] = "${cDim}$qText${rst}" + (" " * [Math]::Max(0, 45 - $qText.Length))
    } else {
        $rows[13] = $qText.PadRight(45)
    }

    # Row 14: Controls
    $ctrlPlain = "[C] Check now   $($g.MidDot)   [R] Change folder"
    if ($UseVT) {
        $rows[14] = "${cGold}[C]${rst} ${cSilver}Check now${rst}   ${cDim}$($g.MidDot)${rst}   ${cGold}[R]${rst} ${cSilver}Change folder${rst}" + (" " * [Math]::Max(0, 45 - $ctrlPlain.Length))
    } else {
        $rows[14] = $ctrlPlain.PadRight(45)
    }

    # Row 15: Close hint (no Ctrl+C)
    $closePlain = "Close window to stop"
    if ($UseVT) {
        $rows[15] = "${cDim}$closePlain${rst}" + (" " * [Math]::Max(0, 45 - $closePlain.Length))
    } else {
        $rows[15] = $closePlain.PadRight(45)
    }

    return $rows
}

function Format-WrappedLines {
    param(
        [string]$Text,
        [int]$MaxWidth = 79,
        [int]$MaxLines = 2
    )
    $norm = ([string]$Text -replace '\s+', ' ').Trim()
    if ([string]::IsNullOrWhiteSpace($norm)) { return @() }
    if ($norm.Length -le $MaxWidth) { return @($norm) }

    $words = $norm -split ' '
    $lines = New-Object System.Collections.Generic.List[string]
    $cur = ""
    $idx = 0

    while ($idx -lt $words.Count) {
        $w = $words[$idx]
        if ([string]::IsNullOrEmpty($w)) { $idx++; continue }

        if ($cur.Length -eq 0) {
            if ($w.Length -le $MaxWidth) {
                $cur = $w
                $idx++
            } else {
                # Hard-break an oversized single token
                if ($lines.Count -eq ($MaxLines - 1)) {
                    $cur = $w.Substring(0, $MaxWidth - 3) + "..."
                    $idx = $words.Count
                    break
                }
                $lines.Add($w.Substring(0, $MaxWidth))
                $words[$idx] = $w.Substring($MaxWidth)
            }
        } elseif (($cur.Length + 1 + $w.Length) -le $MaxWidth) {
            $cur = "$cur $w"
            $idx++
        } else {
            if ($lines.Count -eq ($MaxLines - 1)) {
                if ($cur.Length -gt ($MaxWidth - 3)) {
                    $cur = $cur.Substring(0, $MaxWidth - 3).TrimEnd() + "..."
                } else {
                    $cur = $cur + "..."
                }
                $idx = $words.Count
                break
            }
            $lines.Add($cur)
            $cur = ""
        }
    }

    if ($cur.Length -gt 0) {
        if ($lines.Count -lt $MaxLines) {
            $lines.Add($cur)
        }
    }

    return @($lines)
}

function Build-LatestUpdateBox {
    param(
        [string]$CommitTitle,
        [bool]$HasSessionUpdate = $false,
        [bool]$UseVT = $true
    )
    $g = $script:Glyph
    $esc = [char]27
    $rst = "${esc}[0m"
    $boxW = 83
    $innerW = 79

    $isEmpty = [string]::IsNullOrWhiteSpace($CommitTitle)
    $wrapped = @(if ($isEmpty) { @("Waiting for first update...") } else { Format-WrappedLines -Text $CommitTitle -MaxWidth $innerW -MaxLines 2 })
    if ($wrapped.Count -eq 0) { $wrapped = @("Waiting for first update...") }

    $leftPlain = "$($g.BoxH) Latest Update "
    $rightPlain = if ($HasSessionUpdate) { " $($g.TriRight) Type /reload in WoW! $($g.BoxH)" } else { "" }
    $fillLen = [Math]::Max(1, $boxW - 2 - $leftPlain.Length - $rightPlain.Length)
    $fillBars = ([string]$g.BoxH) * $fillLen

    $boxRows = New-Object System.Collections.Generic.List[string]

    if ($UseVT) {
        $cBorder = if ($HasSessionUpdate) { "${esc}[38;2;204;168;92m" } else { "${esc}[38;2;56;96;112m" }
        $cLabel  = if ($HasSessionUpdate) { "${esc}[38;2;252;226;148m" } else { "${esc}[38;2;228;194;118m" }
        $cCall   = "${esc}[38;2;252;226;148m"
        $cText   = if ($isEmpty) { "${esc}[38;2;92;104;120m" } else { "${esc}[38;2;214;222;232m" }

        $topRight = if ($HasSessionUpdate) { " ${cCall}$($g.TriRight) Type /reload in WoW!${rst} ${cBorder}$($g.BoxH)" } else { "" }
        $topLine = "${cBorder}$($g.BoxTL)$($g.BoxH)${rst} ${cLabel}Latest Update${rst} ${cBorder}${fillBars}${topRight}$($g.BoxTR)${rst}"
        $boxRows.Add($topLine)

        foreach ($line in $wrapped) {
            $pad = " " * [Math]::Max(0, $innerW - $line.Length)
            $boxRows.Add("${cBorder}$($g.BoxV)${rst} ${cText}${line}${rst}${pad} ${cBorder}$($g.BoxV)${rst}")
        }

        $botBars = ([string]$g.BoxH) * ($boxW - 2)
        $boxRows.Add("${cBorder}$($g.BoxBL)${botBars}$($g.BoxBR)${rst}")
    } else {
        $topRight = if ($HasSessionUpdate) { " $($g.TriRight) Type /reload in WoW! $($g.BoxH)" } else { "" }
        $boxRows.Add("$($g.BoxTL)${leftPlain}${fillBars}${topRight}$($g.BoxTR)")
        foreach ($line in $wrapped) {
            $pad = " " * [Math]::Max(0, $innerW - $line.Length)
            $boxRows.Add("$($g.BoxV) ${line}${pad} $($g.BoxV)")
        }
        $botBars = ([string]$g.BoxH) * ($boxW - 2)
        $boxRows.Add("$($g.BoxBL)${botBars}$($g.BoxBR)")
    }

    return @($boxRows)
}

function Render-DashboardFrame {
    param(
        [string[]]$EmblemRows,
        [string[]]$PanelRows,
        [string[]]$UpdateBoxRows = @(),
        [string]$State,
        [int]$RemainingSeconds,
        [bool]$UseVT,
        [ref]$LastSizeKey
    )
    $winW = 100
    $winH = 30
    try {
        $winW = [Console]::WindowWidth
        $winH = [Console]::WindowHeight
    } catch {}

    $sizeKey = "$winW,$winH"
    if ($LastSizeKey.Value -ne $sizeKey) {
        $LastSizeKey.Value = $sizeKey
        try { Clear-Host } catch {}
    }

    if ($winW -lt 86 -or $winH -lt 23) {
        # Compact stacked fallback for narrow/short terminals
        try {
            if ($UseVT) {
                [Console]::Write(([char]27) + "[H")
            } else {
                [Console]::SetCursorPosition(0, 0)
            }
        } catch {}
        $statusText = switch ($State) {
            "Checking"    { "PVPAE Watcher  |  Checking GitHub..." }
            "Downloading" { "PVPAE Watcher  |  Installing update..." }
            "Updated"     { "PVPAE Watcher  |  Updated! Type /reload in WoW!" }
            "Error"       { "PVPAE Watcher  |  Retrying in ${RemainingSeconds}s..." }
            default       { "PVPAE Watcher  |  Up to date  |  Next in ${RemainingSeconds}s" }
        }
        $padW = [Math]::Max(20, $winW - 2)
        Write-Host (" " + $statusText.PadRight($padW).Substring(0, $padW)) -ForegroundColor Yellow
        Write-Host (" " + "[C] Check now | [R] Change folder | Close window to stop".PadRight($padW).Substring(0, $padW)) -ForegroundColor DarkGray
        return
    }

    $sb = New-Object System.Text.StringBuilder
    if ($UseVT) {
        [void]$sb.Append(([char]27) + "[H")
    } else {
        try { [Console]::SetCursorPosition(0, 0) } catch {}
    }

    [void]$sb.AppendLine("")
    for ($r = 0; $r -lt 16; $r++) {
        [void]$sb.Append("  ")
        [void]$sb.Append($EmblemRows[$r])
        [void]$sb.Append("   ")
        [void]$sb.AppendLine($PanelRows[$r])
    }
    if ($UpdateBoxRows.Count -gt 0) {
        [void]$sb.AppendLine("")
        foreach ($uRow in $UpdateBoxRows) {
            [void]$sb.Append("  ")
            [void]$sb.AppendLine($uRow)
        }
    }
    if ($UseVT) {
        [void]$sb.Append(([char]27) + "[J")
    }

    try {
        [Console]::Write($sb.ToString())
    } catch {
        # Fallback if Console::Write is unavailable
        Write-Host $sb.ToString() -NoNewline
    }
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

    $origOutEnc = $null
    $useVT = $false
    $script:ConsoleDashboardActive = $true

    try {
        $cfg = Get-Config
        if ($null -eq $cfg -or [string]::IsNullOrWhiteSpace($cfg.addonPath)) {
            $script:ConsoleDashboardActive = $false
            Invoke-SetupWizard
            $cfg = Get-Config
            $script:ConsoleDashboardActive = $true
        }

        $pollSec = $script:PollIntervalSeconds
        try { $Host.UI.RawUI.WindowTitle = "PVPAE Watcher" } catch {}

        try {
            $origOutEnc = [Console]::OutputEncoding
            [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
        } catch {}

        $useVT = Enable-ConsoleVT
        try { [Console]::CursorVisible = $false } catch {}
        try { Clear-Host } catch {}

        $wordmarkRows = Build-WordmarkRows -UseVT $useVT
        $emblemFrames = if ($useVT) { Build-EmblemFrames } else { $null }
        $plainEmblem  = if (-not $useVT) { Build-PlainEmblemRows } else { $null }

        Write-Log "Watcher started ($($cfg.owner)/$($cfg.repo)@$($cfg.branch) -> $($cfg.addonPath), every ${pollSec}s)." "INFO"

        $frameIdx = 0
        $script:LastSyncFrame = 0
        $quipIdx = 0
        $pollCount = 0
        $sessionUpdateNote = ""
        $hasSessionUpdate = $false
        $lastSizeKey = ""

        $initState = Get-State
        $latestCommitTitle = if ($initState -and $initState.lastCommitMessage) { [string]$initState.lastCommitMessage } else { "" }
        if ([string]::IsNullOrWhiteSpace($latestCommitTitle) -and $initState -and -not [string]::IsNullOrWhiteSpace($initState.lastCommitSha)) {
            $latestCommitTitle = Get-LatestCommitTitle -CheckOwner $cfg.owner -CheckRepo $cfg.repo -CheckBranch $cfg.branch -TargetSha $initState.lastCommitSha
        }
        $updateBox = Build-LatestUpdateBox -CommitTitle $latestCommitTitle -HasSessionUpdate $hasSessionUpdate -UseVT $useVT

        $getEmblemRowSet = {
            param([string]$St, [int]$Idx)
            if ($useVT) {
                $set = $emblemFrames[$St]
                return $set[$Idx % $set.Count]
            }
            return $plainEmblem
        }

        while ($true) {
            # 1. Checking state
            $panel = Build-DashboardPanel -WordmarkRows $wordmarkRows -State "Checking" -RemainingSeconds $pollSec -TotalSeconds $pollSec -FrameIdx $frameIdx -SessionUpdateNote $sessionUpdateNote -QuipIdx $quipIdx -UseVT $useVT
            Render-DashboardFrame -EmblemRows (& $getEmblemRowSet "Checking" $frameIdx) -PanelRows $panel -UpdateBoxRows $updateBox -State "Checking" -RemainingSeconds $pollSec -UseVT $useVT -LastSizeKey ([ref]$lastSizeKey)

            $onStatus = {
                param([string]$SyncState)
                if ($SyncState -eq "Downloading") {
                    $script:LastSyncFrame = ($script:LastSyncFrame + 1)
                    $dlPanel = Build-DashboardPanel -WordmarkRows $wordmarkRows -State "Downloading" -RemainingSeconds $pollSec -TotalSeconds $pollSec -FrameIdx $script:LastSyncFrame -SessionUpdateNote $sessionUpdateNote -QuipIdx $quipIdx -UseVT $useVT
                    Render-DashboardFrame -EmblemRows (& $getEmblemRowSet "Checking" $script:LastSyncFrame) -PanelRows $dlPanel -UpdateBoxRows $updateBox -State "Downloading" -RemainingSeconds $pollSec -UseVT $useVT -LastSizeKey ([ref]$lastSizeKey)
                }
            }

            $res = Sync-Addon -Config $cfg -OnStatus $onStatus

            $loopState = "Idle"
            $errDetail = "Connection hiccup"
            if ($res.Status -eq "Updated") {
                try { $Host.UI.RawUI.WindowTitle = "PVPAE Watcher - /reload in WoW!" } catch {}
                try { [System.Media.SystemSounds]::Asterisk.Play() } catch {}

                $msgText = if ($res.Message) { [string]$res.Message } else { "Addon files updated." }
                $msgText = ($msgText -replace '\b[0-9a-fA-F]{7,40}\b', '').Trim(' ', '-', ':')
                if ([string]::IsNullOrWhiteSpace($msgText)) { $msgText = "Addon files updated." }
                $latestCommitTitle = $msgText
                $hasSessionUpdate = $true
                $updateBox = Build-LatestUpdateBox -CommitTitle $latestCommitTitle -HasSessionUpdate $hasSessionUpdate -UseVT $useVT

                # Celebratory 16-frame burst (~2.2s)
                $abortBurst = $false
                for ($bIdx = 0; $bIdx -lt 16; $bIdx++) {
                    $uPanel = Build-DashboardPanel -WordmarkRows $wordmarkRows -State "Updated" -RemainingSeconds $pollSec -TotalSeconds $pollSec -FrameIdx $bIdx -SessionUpdateNote $sessionUpdateNote -QuipIdx $quipIdx -UseVT $useVT
                    Render-DashboardFrame -EmblemRows (& $getEmblemRowSet "Updated" $bIdx) -PanelRows $uPanel -UpdateBoxRows $updateBox -State "Updated" -RemainingSeconds $pollSec -UseVT $useVT -LastSizeKey ([ref]$lastSizeKey)
                    try {
                        if ([Console]::KeyAvailable) {
                            $k = [Console]::ReadKey($true)
                            if ($k.Key -eq [ConsoleKey]::C) { $abortBurst = $true; break }
                        }
                    } catch {}
                    Start-Sleep -Milliseconds 140
                }
                if ($abortBurst) { continue }
                $loopState = "Idle"
            } elseif ($res.Status -eq "NotModified") {
                $loopState = "Idle"
            } else {
                $loopState = "Error"
                if ($res.PSObject.Properties["Code"] -and ($res.Code -eq 403 -or $res.Code -eq 429)) {
                    $errDetail = "Rate limited - retrying"
                } else {
                    $errDetail = "Connection hiccup"
                }
            }

            $pollCount++
            if (($pollCount % 2) -eq 0) {
                $quipIdx++
            }

            # 2. Animated countdown loop
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $reconfigured = $false
            while ($sw.Elapsed.TotalSeconds -lt $pollSec) {
                $remaining = [int][Math]::Ceiling($pollSec - $sw.Elapsed.TotalSeconds)
                if ($remaining -lt 0) { $remaining = 0 }

                $panel = Build-DashboardPanel -WordmarkRows $wordmarkRows -State $loopState -RemainingSeconds $remaining -TotalSeconds $pollSec -FrameIdx $frameIdx -SessionUpdateNote $sessionUpdateNote -QuipIdx $quipIdx -UseVT $useVT -ErrorDetail $errDetail
                Render-DashboardFrame -EmblemRows (& $getEmblemRowSet $loopState $frameIdx) -PanelRows $panel -UpdateBoxRows $updateBox -State $loopState -RemainingSeconds $remaining -UseVT $useVT -LastSizeKey ([ref]$lastSizeKey)
                $frameIdx++

                $checkNow = $false
                try {
                    if ([Console]::KeyAvailable) {
                        $key = [Console]::ReadKey($true)
                        if ($key.Key -eq [ConsoleKey]::C) {
                            $checkNow = $true
                        } elseif ($key.Key -eq [ConsoleKey]::R) {
                            $script:ConsoleDashboardActive = $false
                            try { [Console]::CursorVisible = $true } catch {}
                            try { Clear-Host } catch {}
                            Invoke-SetupWizard
                            $cfg = Get-Config
                            $script:ConsoleDashboardActive = $true
                            try { [Console]::CursorVisible = $false } catch {}
                            try { Clear-Host } catch {}
                            $lastSizeKey = ""
                            $reconfigured = $true
                            break
                        } elseif ($key.Key -eq [ConsoleKey]::Spacebar) {
                            $quipIdx++
                        }
                    }
                } catch {}

                if ($checkNow) { break }
                Start-Sleep -Milliseconds 140
            }

            if (-not $reconfigured) {
                $cfg = Get-Config
            }
        }
    } finally {
        $script:ConsoleDashboardActive = $false
        if ($useVT) {
            try { [Console]::Write(([char]27) + "[0m") } catch {}
        }
        try { [Console]::CursorVisible = $true } catch {}
        if ($null -ne $origOutEnc) {
            try { [Console]::OutputEncoding = $origOutEnc } catch {}
        }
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
