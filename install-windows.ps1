#Requires -Version 5.1
<#
.SYNOPSIS
    Install Active Directory assessment tooling on Windows. Authorised testing only.

.DESCRIPTION
    Self-contained, idempotent installer for AD assessment tools on native Windows.
    It installs runtimes with winget (user scope), Python tools with pipx, Evil-WinRM
    with RubyGems, downloads verified Go release binaries, clones/downloads native
    Windows offensive binaries, and fetches PowerShell scripts pinned to a commit.

    This is a SETUP script, not an attack or scanning tool. It never asks for domain
    credentials, never tests an AD target, and never executes the downloaded Windows
    binaries. Use the installed tools only where you are explicitly authorised to test.

    IMPORTANT NOTES
      * STATICALLY WRITTEN, NOT EXECUTED ON WINDOWS. This script was authored without
        a Windows host and has NOT been run, lint-checked (Invoke-ScriptAnalyzer /
        [Parser]::ParseFile), or otherwise validated on Windows. Review before running.
      * Targets Windows PowerShell 5.1+ and PowerShell 7+.
      * The winget package IDs are BEST-EFFORT and UNVERIFIED.
      * Microsoft Defender will very likely quarantine mimikatz, LaZagne, Rubeus and
        similar binaries. This installer NEVER disables antivirus and NEVER adds
        exclusions. Deciding on exclusions is left entirely to the operator.
      * Some asset names and upstream layouts are per the project spec and unverified;
        where an upstream file name differs, that single step is recorded FAIL and the
        run continues.

.PARAMETER Yes
    Noninteractive. Skip the confirmation prompt. Does not change what is installed.

.PARAMETER DryRun
    Print the intended actions and change nothing. Performs NO installs, downloads,
    PATH changes, winget / pipx / gem calls, or network fetches.

.PARAMETER SkipSystem
    Skip the system-package (winget runtime) phase.

.PARAMETER RequireChecksums
    Refuse any binary or archive that has no published SHA-256 (recorded FAIL). Git
    source clones and raw-GitHub scripts are unaffected. The REQUIRE_CHECKSUMS=1
    environment variable has the same effect.

.PARAMETER Phase
    Run a single phase. One of: all, system, python, ruby, standalone, repos, windows,
    powershell, verify. Default: all.

.PARAMETER Help
    Show this help (equivalent to Get-Help on this script) and exit.

.EXAMPLE
    .\install-windows.ps1
    Prompt for confirmation, then install everything.

.EXAMPLE
    .\install-windows.ps1 -Yes -SkipSystem
    Reinstall tools without touching system runtimes, no prompt.

.EXAMPLE
    .\install-windows.ps1 -DryRun
    Show what would happen without changing anything.

.EXAMPLE
    .\install-windows.ps1 -Yes -Phase powershell
    Retry only the PowerShell-script downloads.

.NOTES
    Install dir: $env:AD_DIR, else "$env:USERPROFILE\Desktop\AD".
    Honoured env vars: AD_DIR, REQUIRE_CHECKSUMS.
    Logs: $AD_DIR\logs\<yyyyMMdd-HHmmss>-<pid>\ (results.tsv, sources.tsv, artifacts.sha256).
    Status vocabulary: OK / FAIL / SKIP. Exit code is nonzero if any step is FAIL.
#>
[CmdletBinding()]
param(
    [switch]$Yes,
    [switch]$DryRun,
    [switch]$SkipSystem,
    [switch]$RequireChecksums,
    [ValidateSet('all', 'system', 'python', 'ruby', 'standalone', 'repos', 'windows', 'powershell', 'verify')]
    [string]$Phase = 'all',
    [switch]$Help
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Script-scoped state (initialised here so StrictMode never sees an unset var).
# ---------------------------------------------------------------------------
$script:DryRun           = [bool]$DryRun
$script:SkipSystem       = [bool]$SkipSystem
$script:RequireChecksums = [bool]$RequireChecksums -or ($env:REQUIRE_CHECKSUMS -eq '1')
$script:Phase            = $Phase
$script:AdDir            = $null
$script:BinDir           = $null
$script:ScriptsDir       = $null
$script:ToolsDir         = $null
$script:LogDir           = $null
$script:WorkDir          = $null
$script:Results          = $null
$script:Manifest         = $null
$script:Artifacts        = $null
$script:Python           = $null
$script:HasWinget        = $false
$script:Arch             = $env:PROCESSOR_ARCHITECTURE
$script:CountOk          = 0
$script:CountFail        = 0
$script:CountSkip        = 0

# ---------------------------------------------------------------------------
# Output helpers (avoid Write-Host; write directly to the console streams).
# ---------------------------------------------------------------------------
function Write-Info {
    param([string]$Message)
    [Console]::Out.WriteLine("[+] $Message")
}

function Write-Warn {
    param([string]$Message)
    [Console]::Error.WriteLine("[!] $Message")
}

function Add-Line {
    param([string]$Path, [string]$Text)
    [System.IO.File]::AppendAllText($Path, $Text + "`n", (New-Object System.Text.UTF8Encoding($false)))
}

function Add-Result {
    param(
        [ValidateSet('OK', 'FAIL', 'SKIP')][string]$Status,
        [string]$Item,
        [string]$Detail
    )
    $clean = ($Detail -replace "`t", ' ' -replace '[\r\n]+', ' ').Trim()
    if (-not $clean) { $clean = '-' }
    if ($script:Results) {
        Add-Line -Path $script:Results -Text ("{0}`t{1}`t{2}" -f $Status, $Item, $clean)
    }
    switch ($Status) {
        'OK'   { $script:CountOk   = $script:CountOk   + 1 }
        'FAIL' { $script:CountFail = $script:CountFail + 1 }
        'SKIP' { $script:CountSkip = $script:CountSkip + 1 }
    }
    $line = "{0}: {1} ({2})" -f $Status, $Item, $clean
    if ($Status -eq 'FAIL') { Write-Warn $line } else { Write-Info $line }
}

function Add-Skip {
    param([string]$Item, [string]$Detail)
    Add-Result -Status SKIP -Item $Item -Detail $Detail
}

# Mirror the Linux `attempt`: run one step, record OK/FAIL, never abort the run.
function Invoke-Attempt {
    param([string]$Name, [scriptblock]$Action)
    Write-Info "Starting $Name"
    try {
        $result = & $Action
        $detail = 'completed'
        if ($null -ne $result) {
            $last = @($result) | Select-Object -Last 1
            if ($last) { $detail = [string]$last }
        }
        Add-Result -Status OK -Item $Name -Detail $detail
    }
    catch {
        Add-Result -Status FAIL -Item $Name -Detail $_.Exception.Message
    }
}

function Test-Selected {
    param([string]$Name)
    return ($script:Phase -eq 'all' -or $script:Phase -eq $Name)
}

# ---------------------------------------------------------------------------
# Native command runner. Logs all output; throws on nonzero exit. EAP is set to
# Continue locally so a native tool writing to stderr does not itself terminate.
# ---------------------------------------------------------------------------
function Invoke-External {
    param([string]$File, [string[]]$Arguments)
    $leaf = Split-Path -Leaf $File
    $log = Join-Path $script:LogDir ($leaf + '.log')
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $File @Arguments 2>&1 | Add-Content -LiteralPath $log
    }
    finally {
        $ErrorActionPreference = $previous
    }
    if ($LASTEXITCODE -ne 0) {
        throw "$leaf exited with code $LASTEXITCODE (see $log)"
    }
}

# Best-effort tool self-check; never fatal (used on the idempotent "already there" path).
function Invoke-ToolCheck {
    param([string]$Path, [string[]]$CheckArgs)
    try { & $Path @CheckArgs *> $null } catch { }
}

# ---------------------------------------------------------------------------
# Security primitives.
# ---------------------------------------------------------------------------
function Test-PEFile {
    param([string]$Path)
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $buffer = New-Object byte[] 2
        $read = $stream.Read($buffer, 0, 2)
        return ($read -eq 2 -and $buffer[0] -eq 0x4D -and $buffer[1] -eq 0x5A)
    }
    finally {
        $stream.Dispose()
    }
}

function Test-ScriptText {
    param([string]$Path)
    $text = Get-Content -LiteralPath $Path -Raw
    if ([string]::IsNullOrWhiteSpace($text)) { throw "Downloaded an empty file, not a script" }
    if ($text.Contains([char]0)) { throw "Downloaded binary content, not a script" }
    if ($text -match '^\s*<(?:!doctype\s+html\b|html\b)') { throw "Downloaded an HTML document, not a script" }
}

function Confirm-Digest {
    param([string]$Item, [string]$Digest)
    if ($script:RequireChecksums -and ($Digest -notmatch '^(sha256:)?[0-9a-fA-F]{64}$')) {
        throw "No published SHA-256 for $Item (-RequireChecksums)"
    }
}

# HTTPS-only download to a staging file, verify SHA-256 when supplied, then move
# into place. Records the hash (or 'unverified') in sources.tsv.
function Invoke-Fetch {
    param(
        [string]$Url,
        [string]$Dest,
        [string]$ExpectedSha256,
        [hashtable]$Form
    )
    if ($Url -notmatch '^https://') { throw "Refusing non-HTTPS URL: $Url" }
    $dir = Split-Path -Parent $Dest
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $stage = "$Dest.part"
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Force }

    $params = @{
        Uri                = $Url
        OutFile            = $stage
        UseBasicParsing    = $true
        MaximumRedirection = 5
        TimeoutSec         = 600
    }
    if ($Form) {
        $params['Method'] = 'Post'
        $params['Body'] = $Form
    }
    Invoke-WebRequest @params

    if (-not (Test-Path -LiteralPath $stage) -or ((Get-Item -LiteralPath $stage).Length -eq 0)) {
        Remove-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue
        throw "Empty download: $Url"
    }

    $actual = (Get-FileHash -LiteralPath $stage -Algorithm SHA256).Hash.ToLowerInvariant()
    $expected = ($ExpectedSha256 -replace '^sha256:', '').ToLowerInvariant()
    if ($expected -and ($actual -ne $expected)) {
        Remove-Item -LiteralPath $stage -Force
        throw "Checksum mismatch for $Url"
    }
    Move-Item -LiteralPath $stage -Destination $Dest -Force

    $recorded = 'unverified'
    if ($expected) { $recorded = $expected }
    Add-Line -Path $script:Manifest -Text ("{0}`t{1}`t{2}`t{3}" -f $actual, $recorded, $Url, $Dest)
}

# Safe ZIP extraction into a fresh empty directory. Rejects traversal, absolute
# and drive-qualified members; never overwrites existing files.
function Expand-SafeArchive {
    param([string]$ArchivePath, [string]$Destination)
    if (Test-Path -LiteralPath $Destination) { throw "Extraction target already exists: $Destination" }
    New-Item -ItemType Directory -Path $Destination | Out-Null
    $root = (Resolve-Path -LiteralPath $Destination).ProviderPath
    $rootPrefix = $root.TrimEnd('\') + '\'

    try { Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue } catch { }

    $zip = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
    try {
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName
            if ($name -match '(^|[\\/])\.\.([\\/]|$)' -or $name -match '^[\\/]' -or $name -match '^[A-Za-z]:') {
                throw "Unsafe archive member: $name"
            }
            $target = [System.IO.Path]::GetFullPath((Join-Path $root $name))
            if (-not $target.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase) -and $target -ne $root) {
                throw "Archive member escapes target: $name"
            }
            if ($name.EndsWith('/')) {
                if (-not (Test-Path -LiteralPath $target)) { New-Item -ItemType Directory -Force -Path $target | Out-Null }
                continue
            }
            $parent = [System.IO.Path]::GetDirectoryName($target)
            if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
            # $false => do not overwrite an existing file.
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $false)
        }
    }
    finally {
        $zip.Dispose()
    }
}

# Atomic placement that never overwrites a pre-existing file. Idempotency checks
# upstream ensure we skip (rather than reach) an already-present destination.
function Publish-Artifact {
    param([string]$Source, [string]$Dest)
    if (Test-Path -LiteralPath $Dest) { throw "Refusing to overwrite existing file: $Dest" }
    $dir = Split-Path -Parent $Dest
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $stage = Join-Path $dir (".ad-install-" + [System.IO.Path]::GetRandomFileName())
    Copy-Item -LiteralPath $Source -Destination $stage
    Move-Item -LiteralPath $stage -Destination $Dest
}

function Install-FromExtracted {
    param([string]$ExtractedDir, [string]$DestDir)
    if (Test-Path -LiteralPath $DestDir) { throw "Refusing to overwrite existing directory: $DestDir" }
    $parent = Split-Path -Parent $DestDir
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    Copy-Item -LiteralPath $ExtractedDir -Destination $DestDir -Recurse
}

# ---------------------------------------------------------------------------
# GitHub helpers.
# ---------------------------------------------------------------------------
function Get-GitHubHeader {
    return @{ 'User-Agent' = 'setup-ad-tools'; 'Accept' = 'application/vnd.github+json' }
}

function Get-GitHubRelease {
    param([string]$Repo, [string]$Tag)
    if ($Tag -eq 'latest') {
        $url = "https://api.github.com/repos/$Repo/releases/latest"
    }
    else {
        $url = "https://api.github.com/repos/$Repo/releases/tags/$Tag"
    }
    return Invoke-RestMethod -Uri $url -Headers (Get-GitHubHeader) -UseBasicParsing -TimeoutSec 90
}

function Resolve-ReleaseAsset {
    param($Release, [string]$Name)
    $assets = @($Release.assets)
    $match = @($assets | Where-Object { $_.name -eq $Name })
    if ($match.Count -ne 1) {
        throw "Expected exactly one release asset named '$Name' (found $($match.Count))"
    }
    $asset = $match[0]
    $digest = ''
    $property = $asset.PSObject.Properties['digest']
    if ($property -and $property.Value) { $digest = [string]$property.Value }
    return [pscustomobject]@{ Url = $asset.browser_download_url; Digest = $digest }
}

function Get-ChecksumFromFile {
    param([string]$Url, [string]$Name)
    $file = Join-Path $script:WorkDir ("checksums-" + [System.IO.Path]::GetRandomFileName() + ".txt")
    Invoke-Fetch -Url $Url -Dest $file -ExpectedSha256 ''
    foreach ($line in (Get-Content -LiteralPath $file)) {
        $cols = $line.Trim() -split '\s+'
        if ($cols.Count -ge 2 -and $cols[-1].TrimStart('*') -eq $Name) {
            return $cols[0].ToLowerInvariant()
        }
    }
    return ''
}

# Return the download URL and (best-available) SHA-256 for a release asset.
# Falls back to the direct release download URL when the API is unavailable.
function Get-ReleaseAssetInfo {
    param([string]$Repo, [string]$Tag, [string]$AssetName)
    try {
        $release = Get-GitHubRelease -Repo $Repo -Tag $Tag
        return Resolve-ReleaseAsset -Release $release -Name $AssetName
    }
    catch {
        Write-Warn "GitHub API unavailable for $Repo ($($_.Exception.Message)); using the direct release URL."
        if ($Tag -eq 'latest') { throw "Cannot resolve 'latest' for $Repo without the GitHub API" }
        $base = "https://github.com/$Repo/releases/download/$Tag"
        $digest = ''
        $version = $Tag.TrimStart('v')
        if ($Repo -eq 'jpillora/chisel') {
            $digest = Get-ChecksumFromFile -Url "$base/chisel_${version}_checksums.txt" -Name $AssetName
        }
        elseif ($Repo -eq 'nicocha30/ligolo-ng') {
            $digest = Get-ChecksumFromFile -Url "$base/ligolo-ng_${version}_checksums.txt" -Name $AssetName
        }
        return [pscustomobject]@{ Url = "$base/$AssetName"; Digest = $digest }
    }
}

function Resolve-GitHubCommit {
    param([string]$Repo, [string]$Branch)
    $git = Get-Command git -ErrorAction SilentlyContinue
    if ($git) {
        $out = & git ls-remote "https://github.com/$Repo.git" "refs/heads/$Branch" 2>$null
        if ($LASTEXITCODE -eq 0 -and $out) {
            $commit = (($out | Select-Object -First 1) -split '\s+')[0]
            if ($commit -match '^[0-9a-f]{40}$') { return $commit }
        }
    }
    $response = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/commits/$Branch" `
        -Headers (Get-GitHubHeader) -UseBasicParsing -TimeoutSec 90
    $commit = [string]$response.sha
    if ($commit -notmatch '^[0-9a-f]{40}$') { throw "Could not resolve a commit for $Repo@$Branch" }
    return $commit
}

# ---------------------------------------------------------------------------
# Tool discovery (handles PATH not yet refreshed in the current session).
# ---------------------------------------------------------------------------
function Find-Tool {
    param([string]$App)
    $command = Get-Command $App -ErrorAction SilentlyContinue
    if ($command) { return $command.Source }
    $candidateDirs = @("$env:USERPROFILE\.local\bin")
    foreach ($dir in $candidateDirs) {
        foreach ($ext in @('', '.exe', '.bat', '.cmd')) {
            $path = Join-Path $dir ($App + $ext)
            if (Test-Path -LiteralPath $path) { return $path }
        }
    }
    return $null
}

# ---------------------------------------------------------------------------
# Installers. Each guards -DryRun at its first side-effecting point and performs
# its own idempotency check before changing anything.
#
# winget package IDs below are BEST-EFFORT and UNVERIFIED (authored without a
# Windows host). Correct any that upstream has changed.
# ---------------------------------------------------------------------------
function Install-WingetPackage {
    param([string]$Id, [string]$Cmd)
    $existing = Get-Command $Cmd -ErrorAction SilentlyContinue
    if ($existing) {
        if (-not $script:DryRun) { Invoke-ToolCheck -Path $existing.Source -CheckArgs @('--version') }
        return "already present: $($existing.Source)"
    }
    if ($script:DryRun) { return "dry-run: would ensure $Id via winget (user scope)" }
    if (-not $script:HasWinget) {
        throw "winget not found; install 'App Installer' from the Microsoft Store, or install $Id manually"
    }
    $wingetArgs = @(
        'install', '--id', $Id, '--exact', '--silent',
        '--scope', 'user',
        '--accept-package-agreements', '--accept-source-agreements'
    )
    Invoke-External -File 'winget' -Arguments $wingetArgs
    return "installed via winget: $Id"
}

function Initialize-Pipx {
    if ($script:DryRun) { return 'dry-run: would bootstrap pipx (pip install --user pipx; pipx ensurepath)' }
    if (-not $script:Python) { throw "Python not found; run the system phase or install Python" }
    Invoke-External -File $script:Python -Arguments @('-m', 'pip', 'install', '--user', '--upgrade', 'pipx')
    Invoke-External -File $script:Python -Arguments @('-m', 'pipx', 'ensurepath')
    return 'pipx ensured'
}

function Install-PipxTool {
    param([string]$Name, [string]$Spec, [string]$App)
    $found = Find-Tool -App $App
    if ($found) {
        if (-not $script:DryRun) { Invoke-ToolCheck -Path $found -CheckArgs @('--help') }
        return "already present: $found"
    }
    if ($script:DryRun) { return "dry-run: would pipx install $Spec (provides $App)" }
    if (-not $script:Python) { throw "Python not found; run the system phase or install Python" }
    Invoke-External -File $script:Python -Arguments @('-m', 'pipx', 'install', $Spec)
    if ($Name -eq 'aclpwn') {
        # aclpwn imports neo4j.v1, removed from newer drivers.
        Invoke-External -File $script:Python -Arguments @('-m', 'pipx', 'inject', '--force', 'aclpwn', 'neo4j-driver==1.7.6', 'setuptools<81')
    }
    $found = Find-Tool -App $App
    if (-not $found) { throw "pipx reported success but '$App' was not found" }
    return "installed via pipx: $Spec"
}

function Install-GemTool {
    param([string]$Gem, [string]$Cmd)
    $existing = Find-Tool -App $Cmd
    if ($existing) {
        if (-not $script:DryRun) { Invoke-ToolCheck -Path $existing -CheckArgs @('--help') }
        return "already present: $existing"
    }
    if ($script:DryRun) { return "dry-run: would run gem install $Gem" }
    $gem = Get-Command gem -ErrorAction SilentlyContinue
    if (-not $gem) { throw "Ruby 'gem' not found; run the system phase or install Ruby" }
    Invoke-External -File 'gem' -Arguments @('install', '--no-document', $Gem)
    return "installed via gem: $Gem"
}

# Go release binary -> bin\<DestName>. $AssetName may be a bare .exe or a .zip.
function Install-GoRelease {
    param(
        [string]$Name, [string]$Repo, [string]$Tag,
        [string]$AssetName, [string]$ExeInZip, [string]$DestName
    )
    $dest = Join-Path $script:BinDir $DestName
    if (Test-Path -LiteralPath $dest) {
        if (Test-PEFile $dest) { return "already present: $dest" }
        throw "Existing non-PE file at $dest"
    }
    if ($script:DryRun) { return "dry-run: would download $AssetName from $Repo@$Tag -> $dest" }
    $info = Get-ReleaseAssetInfo -Repo $Repo -Tag $Tag -AssetName $AssetName
    Confirm-Digest -Item $AssetName -Digest $info.Digest
    $download = Join-Path $script:WorkDir $AssetName
    Invoke-Fetch -Url $info.Url -Dest $download -ExpectedSha256 $info.Digest
    if ($AssetName -match '\.zip$') {
        $extract = Join-Path $script:WorkDir ($Name + '-extract')
        Expand-SafeArchive -ArchivePath $download -Destination $extract
        $exe = Get-ChildItem -LiteralPath $extract -Recurse -File -Filter $ExeInZip | Select-Object -First 1
        if (-not $exe) { throw "Expected '$ExeInZip' inside $AssetName" }
        if (-not (Test-PEFile $exe.FullName)) { throw "Not a PE file: $($exe.FullName)" }
        Publish-Artifact -Source $exe.FullName -Dest $dest
    }
    else {
        if (-not (Test-PEFile $download)) { throw "Not a PE file: $AssetName" }
        Publish-Artifact -Source $download -Dest $dest
    }
    return "installed: $dest"
}

# Release asset -> bin\<Name>.exe (single exe) or bin\<Name>\ (whole archive).
function Install-WindowsRelease {
    param(
        [string]$Name, [string]$Repo, [string]$Tag, [string]$AssetName,
        [switch]$AsDirectory, [string]$ExeInZip
    )
    if ($AsDirectory) { $dest = Join-Path $script:BinDir $Name }
    else { $dest = Join-Path $script:BinDir ($Name + '.exe') }
    if (Test-Path -LiteralPath $dest) { return "already present: $dest" }
    if ($script:DryRun) { return "dry-run: would download $AssetName from $Repo@$Tag -> $dest" }

    $info = Get-ReleaseAssetInfo -Repo $Repo -Tag $Tag -AssetName $AssetName
    Confirm-Digest -Item $AssetName -Digest $info.Digest
    $download = Join-Path $script:WorkDir $AssetName
    Invoke-Fetch -Url $info.Url -Dest $download -ExpectedSha256 $info.Digest

    if ($AssetName -match '\.zip$') {
        $extract = Join-Path $script:WorkDir ($Name + '-extract')
        Expand-SafeArchive -ArchivePath $download -Destination $extract
        $exes = @(Get-ChildItem -LiteralPath $extract -Recurse -File -Filter '*.exe')
        if ($exes.Count -eq 0) { throw "No .exe found inside $AssetName" }
        foreach ($exe in $exes) {
            if (-not (Test-PEFile $exe.FullName)) { throw "Not a PE file: $($exe.FullName)" }
        }
        if ($AsDirectory) {
            Install-FromExtracted -ExtractedDir $extract -DestDir $dest
        }
        else {
            $pick = $exes[0]
            if ($ExeInZip) {
                $pick = $exes | Where-Object { $_.Name -eq $ExeInZip } | Select-Object -First 1
                if (-not $pick) { throw "Expected '$ExeInZip' inside $AssetName" }
            }
            Publish-Artifact -Source $pick.FullName -Dest $dest
        }
    }
    else {
        if (-not (Test-PEFile $download)) { throw "Not a PE file: $AssetName" }
        Publish-Artifact -Source $download -Dest $dest
    }
    return "installed: $dest"
}

# Raw file from a repo (e.g. a committed .exe), pinned to a resolved commit.
function Install-RawExe {
    param([string]$Name, [string]$Repo, [string]$Branch, [string]$PathInRepo)
    $dest = Join-Path $script:BinDir ($Name + '.exe')
    if (Test-Path -LiteralPath $dest) { return "already present: $dest" }
    if ($script:DryRun) { return "dry-run: would download $PathInRepo from $Repo@$Branch -> $dest" }
    $commit = Resolve-GitHubCommit -Repo $Repo -Branch $Branch
    $url = "https://raw.githubusercontent.com/$Repo/$commit/$PathInRepo"
    $download = Join-Path $script:WorkDir ($Name + '.exe')
    Invoke-Fetch -Url $url -Dest $download -ExpectedSha256 ''
    if (-not (Test-PEFile $download)) { throw "Not a PE file: $url" }
    Publish-Artifact -Source $download -Dest $dest
    return "installed: $dest (pinned $commit)"
}

function Install-GitCollection {
    param([string]$Name, [string]$Repo, [string]$DestDir)
    if (Test-Path -LiteralPath $DestDir) {
        if (Test-Path -LiteralPath (Join-Path $DestDir '.git')) {
            $commit = (& git -C $DestDir rev-parse HEAD 2>$null)
            if ($LASTEXITCODE -eq 0 -and $commit) {
                Add-Line -Path $script:Manifest -Text ("{0}`tgit-commit`thttps://github.com/{1}`t{2}" -f $commit.Trim(), $Repo, $DestDir)
            }
            return "existing checkout kept: $DestDir"
        }
        throw "Refusing to replace non-git directory: $DestDir"
    }
    if ($script:DryRun) { return "dry-run: would git clone $Repo -> $DestDir" }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        throw "git not found; run the system phase or install Git"
    }
    $stage = Join-Path $script:WorkDir ($Name + '-clone')
    Invoke-External -File 'git' -Arguments @('-c', 'core.hooksPath=NUL', 'clone', '--depth', '1', "https://github.com/$Repo.git", $stage)
    $parent = Split-Path -Parent $DestDir
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    Move-Item -LiteralPath $stage -Destination $DestDir
    $commit = (& git -C $DestDir rev-parse HEAD 2>$null)
    if ($LASTEXITCODE -eq 0 -and $commit) {
        Add-Line -Path $script:Manifest -Text ("{0}`tgit-commit`thttps://github.com/{1}`t{2}" -f $commit.Trim(), $Repo, $DestDir)
    }
    return "cloned: $DestDir"
}

function Install-SysinternalsZip {
    param([string]$Name, [string]$Url, [string]$RequiredExe, [string]$DestName)
    $dest = Join-Path $script:BinDir $DestName
    if (Test-Path -LiteralPath $dest) { return "already present: $dest" }
    if ($script:DryRun) { return "dry-run: would download $Url -> $dest ($RequiredExe)" }
    # Sysinternals publishes no per-file SHA-256; this is skipped under -RequireChecksums.
    Confirm-Digest -Item $Name -Digest ''
    $download = Join-Path $script:WorkDir ($Name + '.zip')
    Invoke-Fetch -Url $Url -Dest $download -ExpectedSha256 ''
    $extract = Join-Path $script:WorkDir ($Name + '-extract')
    Expand-SafeArchive -ArchivePath $download -Destination $extract
    $exe = Get-ChildItem -LiteralPath $extract -Recurse -File -Filter $RequiredExe | Select-Object -First 1
    if (-not $exe) { throw "Expected '$RequiredExe' inside $Name" }
    if (-not (Test-PEFile $exe.FullName)) { throw "Not a PE file: $($exe.FullName)" }
    Publish-Artifact -Source $exe.FullName -Dest $dest
    return "installed: $dest"
}

function Install-AdFind {
    $destDir = Join-Path $script:BinDir 'AdFind'
    if (Test-Path -LiteralPath $destDir) { return "already present: $destDir" }
    if ($script:DryRun) { return "dry-run: would download AdFind.zip from joeware.net -> $destDir" }
    # joeware publishes no SHA-256; skipped under -RequireChecksums.
    Confirm-Digest -Item 'AdFind' -Digest ''
    $download = Join-Path $script:WorkDir 'AdFind.zip'
    Invoke-Fetch -Url 'https://www.joeware.net/downloads/dl2.php' -Dest $download -ExpectedSha256 '' -Form @{ download = 'AdFind.zip' }
    $extract = Join-Path $script:WorkDir 'AdFind-extract'
    # NOTE: the joeware ZIP may be password-protected. .NET ZipArchive cannot decrypt
    # legacy-encrypted entries, so this step may FAIL and require manual extraction.
    Expand-SafeArchive -ArchivePath $download -Destination $extract
    $exe = Get-ChildItem -LiteralPath $extract -Recurse -File -Filter 'AdFind.exe' | Select-Object -First 1
    if (-not $exe) { throw "AdFind.exe not found (archive may be password-protected; extract manually)" }
    if (-not (Test-PEFile $exe.FullName)) { throw "Not a PE file: $($exe.FullName)" }
    Install-FromExtracted -ExtractedDir $extract -DestDir $destDir
    return "installed: $destDir"
}

function Install-PsScript {
    param([string]$Name, [string]$Repo, [string]$Branch, [string]$PathInRepo)
    $dest = Join-Path $script:ScriptsDir $Name
    if (Test-Path -LiteralPath $dest) { return "already present: $dest" }
    if ($script:DryRun) { return "dry-run: would download $PathInRepo from $Repo (pinned commit) -> $dest" }
    $commit = Resolve-GitHubCommit -Repo $Repo -Branch $Branch
    $url = "https://raw.githubusercontent.com/$Repo/$commit/$PathInRepo"
    $download = Join-Path $script:WorkDir $Name
    Invoke-Fetch -Url $url -Dest $download -ExpectedSha256 ''
    Test-ScriptText -Path $download
    Publish-Artifact -Source $download -Dest $dest
    return "installed: $dest (pinned $commit)"
}

# Add one entry to the USER PATH (idempotent); never touches the machine PATH.
function Add-UserPathEntry {
    param([string]$Entry)
    if ($script:DryRun) { return "dry-run: would add '$Entry' to the user PATH" }
    $current = [System.Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not $current) { $current = '' }
    $parts = @($current -split ';' | Where-Object { $_ -ne '' })
    if ($parts -contains $Entry) { return "already on user PATH: $Entry" }
    $updated = (@($parts + $Entry) -join ';')
    [System.Environment]::SetEnvironmentVariable('Path', $updated, 'User')
    $env:Path = "$env:Path;$Entry"
    return "added to user PATH: $Entry"
}

# ---------------------------------------------------------------------------
# Phase bodies.
# ---------------------------------------------------------------------------
function Invoke-SystemPhase {
    # winget IDs are BEST-EFFORT and UNVERIFIED.
    $packages = @(
        @{ Id = 'Git.Git';                               Cmd = 'git' },
        @{ Id = 'Python.Python.3.12';                    Cmd = 'python' },
        @{ Id = 'GoLang.Go';                             Cmd = 'go' },
        @{ Id = 'RubyInstallerTeam.RubyWithDevKit.3.4';  Cmd = 'ruby' }
    )
    if (-not $script:DryRun -and -not $script:HasWinget) {
        Write-Warn "winget was not found. Install 'App Installer' from the Microsoft Store (or install the runtimes manually), then re-run."
    }
    foreach ($package in $packages) {
        if (-not $script:DryRun -and -not $script:HasWinget) {
            Add-Skip $package.Id 'winget not found; install "App Installer" from the Microsoft Store, or install this runtime manually.'
            continue
        }
        Invoke-Attempt "system-$($package.Cmd)" { Install-WingetPackage -Id $package.Id -Cmd $package.Cmd }.GetNewClosure()
    }
    # Native Windows alternatives exist for these Linux CLI tools; not installed.
    Add-Skip 'smbclient'  'Not applicable on Windows; use the built-in SMB client / net.exe, or nxc.'
    Add-Skip 'rpcclient'  'Not applicable on Windows; use nxc or native RPC tooling.'
    Add-Skip 'ldapsearch' 'Not applicable on Windows; use nxc/ldap tooling or AD PowerShell.'
}

function Invoke-PythonPhase {
    Invoke-Attempt 'pipx-bootstrap' { Initialize-Pipx }

    # Name | pip spec | provided command
    $tools = @(
        @{ Name = 'netexec';            Spec = 'git+https://github.com/Pennyw0rth/NetExec.git';          App = 'nxc' },
        @{ Name = 'impacket';           Spec = 'impacket';                                               App = 'secretsdump.py' },
        @{ Name = 'bloodhound';         Spec = 'bloodhound';                                             App = 'bloodhound-python' },
        @{ Name = 'bloodhound-import';  Spec = 'bloodhound-import';                                      App = 'bloodhound-import' },
        @{ Name = 'certipy-ad';         Spec = 'certipy-ad';                                             App = 'certipy' },
        @{ Name = 'coercer';            Spec = 'coercer';                                                App = 'coercer' },
        @{ Name = 'mitm6';              Spec = 'mitm6';                                                  App = 'mitm6' },
        @{ Name = 'ldapdomaindump';     Spec = 'ldapdomaindump';                                         App = 'ldapdomaindump' },
        @{ Name = 'pywerview';          Spec = 'pywerview';                                              App = 'pywerview' },
        @{ Name = 'ldeep';              Spec = 'ldeep';                                                  App = 'ldeep' },
        @{ Name = 'donpapi';            Spec = 'donpapi';                                                App = 'donpapi' },
        @{ Name = 'smbmap';             Spec = 'smbmap';                                                 App = 'smbmap' },
        @{ Name = 'bloodyAD';           Spec = 'bloodyAD';                                               App = 'bloodyAD' },
        @{ Name = 'aclpwn';             Spec = 'aclpwn';                                                 App = 'aclpwn' },
        @{ Name = 'adexplorersnapshot'; Spec = 'git+https://github.com/c3c/ADExplorerSnapshot.py.git';  App = 'ADExplorerSnapshot.py' }
    )
    foreach ($tool in $tools) {
        Invoke-Attempt $tool.Name { Install-PipxTool -Name $tool.Name -Spec $tool.Spec -App $tool.App }.GetNewClosure()
    }
    Write-Warn "mitm6 requires Npcap on Windows (https://npcap.com). Install it separately before using mitm6."
    Add-Skip 'crackmapexec' 'Intentionally skipped; the maintained replacement NetExec provides nxc.'
    Add-Skip 'bloodhound-gui' 'External infrastructure: install the BloodHound GUI separately (not installed here).'
    Add-Skip 'neo4j'          'External infrastructure: run Neo4j separately for BloodHound (not installed here).'
}

function Invoke-RubyPhase {
    Invoke-Attempt 'evil-winrm' { Install-GemTool -Gem 'evil-winrm' -Cmd 'evil-winrm' }
}

function Invoke-StandalonePhase {
    if ($script:Arch -eq 'ARM64') {
        Write-Warn "ARM64 host detected. No arm64 kerbrute build exists; the amd64 binary is used (runs under emulation)."
    }
    # kerbrute: no arm64 Windows build exists; the amd64 exe is used on all archs.
    Invoke-Attempt 'kerbrute' {
        Install-GoRelease -Name 'kerbrute' -Repo 'ropnop/kerbrute' -Tag 'v1.0.3' `
            -AssetName 'kerbrute_windows_amd64.exe' -DestName 'kerbrute.exe'
    }
    # Asset names per project spec; unverified against upstream.
    Invoke-Attempt 'chisel' {
        Install-GoRelease -Name 'chisel' -Repo 'jpillora/chisel' -Tag 'v1.12.0' `
            -AssetName 'chisel_1.12.0_windows_amd64.zip' -ExeInZip 'chisel.exe' -DestName 'chisel.exe'
    }
    Invoke-Attempt 'ligolo-proxy' {
        Install-GoRelease -Name 'ligolo-proxy' -Repo 'nicocha30/ligolo-ng' -Tag 'v0.9.2' `
            -AssetName 'ligolo-ng_proxy_0.9.2_windows_amd64.zip' -ExeInZip 'proxy.exe' -DestName 'ligolo-proxy.exe'
    }
}

function Invoke-ReposPhase {
    # Git-clone binary collections (natively runnable on Windows).
    Invoke-Attempt 'GhostPack' {
        Install-GitCollection -Name 'GhostPack' -Repo 'r3motecontrol/Ghostpack-CompiledBinaries' `
            -DestDir (Join-Path $script:BinDir 'GhostPack')
    }
    Invoke-Attempt 'SharpCollection' {
        Install-GitCollection -Name 'SharpCollection' -Repo 'Flangvik/SharpCollection' `
            -DestDir (Join-Path $script:BinDir 'SharpCollection')
    }
    # SweetPotato: SOURCE only (not a built binary).
    Invoke-Attempt 'SweetPotato-source' {
        Install-GitCollection -Name 'SweetPotato' -Repo 'CCob/SweetPotato' `
            -DestDir (Join-Path $script:ToolsDir 'SweetPotato')
    }
    # Linux-only repo tools: not applicable on Windows.
    Add-Skip 'Responder'    'Linux-only; not applicable on Windows (use native tooling / Inveigh).'
    Add-Skip 'enum4linux-ng' 'Linux-only; not applicable on Windows (use nxc / native enumeration).'
}

function Invoke-WindowsPhase {
    Write-Warn "Microsoft Defender will likely quarantine mimikatz, LaZagne, Rubeus and similar tools. This installer never disables AV and never adds exclusions - decide on exclusions yourself."

    Invoke-Attempt 'PetitPotam' {
        Install-RawExe -Name 'PetitPotam' -Repo 'topotam/PetitPotam' -Branch 'main' -PathInRepo 'PetitPotam.exe'
    }
    Invoke-Attempt 'PrintSpoofer64' {
        Install-WindowsRelease -Name 'PrintSpoofer64' -Repo 'itm4n/PrintSpoofer' -Tag 'v1.0' -AssetName 'PrintSpoofer64.exe'
    }
    Invoke-Attempt 'GodPotato-NET4' {
        Install-WindowsRelease -Name 'GodPotato-NET4' -Repo 'BeichenDream/GodPotato' -Tag 'V1.20' -AssetName 'GodPotato-NET4.exe'
    }
    Invoke-Attempt 'JuicyPotato' {
        Install-WindowsRelease -Name 'JuicyPotato' -Repo 'ohpe/juicy-potato' -Tag 'v0.1' -AssetName 'JuicyPotato.exe'
    }
    Invoke-Attempt 'RoguePotato' {
        Install-WindowsRelease -Name 'RoguePotato' -Repo 'antonioCoco/RoguePotato' -Tag '1.0' -AssetName 'RoguePotato.zip' -AsDirectory
    }
    Invoke-Attempt 'RemotePotato0' {
        Install-WindowsRelease -Name 'RemotePotato0' -Repo 'antonioCoco/RemotePotato0' -Tag '1.2' -AssetName 'RemotePotato0.zip' -AsDirectory
    }
    Invoke-Attempt 'PsExec' {
        Install-SysinternalsZip -Name 'PSTools' -Url 'https://download.sysinternals.com/files/PSTools.zip' `
            -RequiredExe 'PsExec64.exe' -DestName 'PsExec64.exe'
    }
    Invoke-Attempt 'mimikatz' {
        Install-WindowsRelease -Name 'mimikatz' -Repo 'gentilkiwi/mimikatz' -Tag 'latest' -AssetName 'mimikatz_trunk.zip' -AsDirectory
    }
    Invoke-Attempt 'LaZagne' {
        Install-WindowsRelease -Name 'LaZagne' -Repo 'AlessandroZ/LaZagne' -Tag 'latest' -AssetName 'LaZagne.exe'
    }
    Invoke-Attempt 'AdFind' { Install-AdFind }
    Invoke-Attempt 'Inveigh' {
        Install-WindowsRelease -Name 'Inveigh' -Repo 'Kevin-Robertson/Inveigh' -Tag 'v2.0.12' `
            -AssetName 'Inveigh-net10.0-win-x64-nativeaot-v2.0.12.zip' -AsDirectory
    }
}

function Invoke-PowerShellPhase {
    Invoke-Attempt 'PowerView' {
        Install-PsScript -Name 'PowerView.ps1' -Repo 'PowerShellMafia/PowerSploit' -Branch 'master' -PathInRepo 'Recon/PowerView.ps1'
    }
    Invoke-Attempt 'PowerUp' {
        Install-PsScript -Name 'PowerUp.ps1' -Repo 'PowerShellMafia/PowerSploit' -Branch 'master' -PathInRepo 'Privesc/PowerUp.ps1'
    }
    Invoke-Attempt 'Inveigh-ps1' {
        Install-PsScript -Name 'Inveigh.ps1' -Repo 'Kevin-Robertson/Inveigh' -Branch 'master' -PathInRepo 'Inveigh.ps1'
    }
    Invoke-Attempt 'DomainPasswordSpray' {
        Install-PsScript -Name 'DomainPasswordSpray.ps1' -Repo 'dafthack/DomainPasswordSpray' -Branch 'master' -PathInRepo 'DomainPasswordSpray.ps1'
    }
}

function Invoke-VerifyPhase {
    if ($script:DryRun) {
        Write-Info 'dry-run: would verify the installed commands and staged binaries.'
        return
    }
    $commands = @(
        'nxc', 'secretsdump.py', 'bloodhound-python', 'bloodhound-import', 'certipy',
        'coercer', 'mitm6', 'ldapdomaindump', 'pywerview', 'ldeep', 'donpapi', 'smbmap',
        'bloodyAD', 'aclpwn', 'ADExplorerSnapshot.py', 'evil-winrm'
    )
    foreach ($command in $commands) {
        Invoke-Attempt "verify-$command" {
            $found = Find-Tool -App $command
            if (-not $found) { throw "not found on PATH or in the user bin directory" }
            return "found: $found"
        }.GetNewClosure()
    }
    $binaries = @('kerbrute.exe', 'chisel.exe', 'ligolo-proxy.exe', 'PsExec64.exe')
    foreach ($binary in $binaries) {
        Invoke-Attempt "verify-$binary" {
            $path = Join-Path $script:BinDir $binary
            if (-not (Test-Path -LiteralPath $path)) { throw "not present under $($script:BinDir)" }
            if (-not (Test-PEFile $path)) { throw "present but not a PE file: $path" }
            return "present: $path"
        }.GetNewClosure()
    }
}

# ---------------------------------------------------------------------------
# Main.
# ---------------------------------------------------------------------------
function Invoke-Main {
    if ($Help) {
        Get-Help -Name $PSCommandPath -Full | Out-Host
        return 0
    }

    # TLS 1.2 for Windows PowerShell 5.1 (PowerShell 7 negotiates modern TLS itself).
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        [System.Net.ServicePointManager]::SecurityProtocol = `
            [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    }

    $script:HasWinget = [bool](Get-Command winget -ErrorAction SilentlyContinue)

    $python = Get-Command python -ErrorAction SilentlyContinue
    if (-not $python) { $python = Get-Command python3 -ErrorAction SilentlyContinue }
    if ($python) { $script:Python = $python.Source } else { $script:Python = $null }

    $base = $env:AD_DIR
    if (-not $base) { $base = Join-Path $env:USERPROFILE 'Desktop\AD' }
    $script:AdDir      = $base
    $script:BinDir     = Join-Path $base 'bin'
    $script:ScriptsDir = Join-Path $base 'scripts'
    $script:ToolsDir   = Join-Path $base 'tools'
    $stamp             = (Get-Date -Format 'yyyyMMdd-HHmmss')
    $script:LogDir     = Join-Path (Join-Path $base 'logs') ("$stamp-$PID")

    foreach ($dir in @($script:BinDir, $script:ScriptsDir, $script:ToolsDir, $script:LogDir)) {
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    }

    $script:Results   = Join-Path $script:LogDir 'results.tsv'
    $script:Manifest  = Join-Path $script:LogDir 'sources.tsv'
    $script:Artifacts = Join-Path $script:LogDir 'artifacts.sha256'
    Add-Line -Path $script:Results -Text ("status`titem`tdetail")
    Add-Line -Path $script:Manifest -Text ("hash`texpected`tsource`tdestination")

    $script:WorkDir = Join-Path $env:TEMP ("ad-tools-" + [System.IO.Path]::GetRandomFileName())
    New-Item -ItemType Directory -Force -Path $script:WorkDir | Out-Null

    Write-Info ("Destination: {0}" -f $script:AdDir)
    Write-Info ("Phase: {0}" -f $script:Phase)
    Write-Info ("PowerShell: {0}  Architecture: {1}" -f $PSVersionTable.PSVersion, $script:Arch)
    if ($script:DryRun) { Write-Info "DRY RUN: nothing will be installed, downloaded, or changed." }
    if ($script:RequireChecksums) { Write-Info "RequireChecksums: binaries/archives without a published SHA-256 are refused." }
    Write-Info "Downloads include third-party compiled Windows tools; this installer never executes them."
    Write-Info "A per-user install is used where possible. Admin is not required or requested."

    if (-not $Yes -and -not $script:DryRun) {
        $answer = Read-Host 'Proceed? [y/N]'
        if ($answer -notmatch '^[Yy]$') {
            Write-Info 'Aborted by user.'
            return 0
        }
    }

    # Allow this process to run downloaded scripts later; never machine-wide.
    if (-not $script:DryRun) {
        try { Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force } catch { }
    }

    try {
        if (Test-Selected 'system') {
            if ($script:SkipSystem) { Write-Info 'Skipping system phase (-SkipSystem).' }
            else { Invoke-SystemPhase }
        }
        if (Test-Selected 'python')     { Invoke-PythonPhase }
        if (Test-Selected 'ruby')       { Invoke-RubyPhase }
        if (Test-Selected 'standalone') { Invoke-StandalonePhase }
        if (Test-Selected 'repos')      { Invoke-ReposPhase }
        if (Test-Selected 'windows')    { Invoke-WindowsPhase }
        if (Test-Selected 'powershell') { Invoke-PowerShellPhase }

        Invoke-Attempt 'user-path-bin' { Add-UserPathEntry -Entry $script:BinDir }

        if (Test-Selected 'verify')     { Invoke-VerifyPhase }

        if (-not $script:DryRun) {
            $files = @(Get-ChildItem -LiteralPath @($script:BinDir, $script:ScriptsDir) -Recurse -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.FullName -notmatch '\\\.git\\' } | Sort-Object FullName)
            foreach ($file in $files) {
                $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
                Add-Line -Path $script:Artifacts -Text ("{0}  {1}" -f $hash, $file.FullName)
            }
        }
    }
    finally {
        if ($script:WorkDir -and (Test-Path -LiteralPath $script:WorkDir)) {
            Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    [Console]::Out.WriteLine('')
    Write-Info ("Results: {0} OK, {1} failed, {2} skipped" -f $script:CountOk, $script:CountFail, $script:CountSkip)
    Write-Info ("Logs: {0}" -f $script:LogDir)
    Write-Info "Open a new terminal (or sign out and back in) so updated user PATH entries take effect."

    if ($script:CountFail -gt 0) { return 1 }
    return 0
}

exit (Invoke-Main)
