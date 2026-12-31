#Requires -Version 5.1
# NOTE: deliberately NO `Set-StrictMode` — this script reads many optional
# environment variables ($env:FORCE, $env:NODE_VERSION, ...) that are unset on
# most machines, and strict mode would turn every such read into a fatal error.
# The bash counterpart (setup.sh) uses `set -u` only with `${VAR:-}` defaults;
# the PowerShell equivalent of that safety is explicit null checks, which this
# script does throughout.
<#
.SYNOPSIS
    setup.ps1 — Portable dev-toolchain bootstrap for Windows (x64).

.DESCRIPTION
    Installs a SELF-CONTAINED toolchain into a SHARED user-level directory
    (default: $env:USERPROFILE\.devtoolchain; override with $env:DEVTOOLCHAIN_HOME),
    so ALL projects on this machine share one toolchain. Re-run on a new
    machine to rebuild:   powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1

    Toolchain (all "latest stable" as of build time, resolved dynamically):
      - .NET 10 SDK          (channel 10.0, latest GA build, via dotnet-install.ps1)
      - JDK 25  (Temurin)    (Eclipse Adoptium — non-Oracle, commercially friendly;
                              zip distribution, no system installer, no admin rights)
      - Node.js  (latest)    (nodejs.org official win-x64 zip)
      - Python   (uv-managed) (astral.sh/uv — installs a self-contained CPython
                              into the toolchain dir; supports venv switching)

    Design goals (mirrors setup.sh):
      * Idempotent         — safe to re-run; skips already-installed tools (-Force to rebuild)
      * Architecture-aware — detects x64 / arm64 (x64 is the primary target)
      * No system writes   — never edits the registry or user PATH; environment is
                             provided by activate.ps1 / activate.bat
      * Reproducible       — resolved versions are recorded in <toolchain>\versions.txt

.PARAMETER Tools
    One or more of: dotnet, jdk, node, python, all.
    Aliases: net->dotnet, java->jdk, py/uv->python, nodejs/npm->node.
    Omit to install everything.

.PARAMETER CheckUpdates
    Compare installed versions with upstream releases and report which tools
    are behind, then exit (no install). Exit code 1 if any tool is behind.

.PARAMETER Upgrade
    Same check, then force-reinstall only the tools that are behind upstream.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 jdk node
.EXAMPLE
    $env:FORCE=1; powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 jdk
#>
[CmdletBinding()]
param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Tools,
    [switch]$CheckUpdates,
    [switch]$Upgrade
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # keeps Invoke-WebRequest fast on PS 5.1

# ---------------------------------------------------------------------------
# 0. Locations.
#    Toolchain installs into the SHARED user-level dir so every project on
#    this machine reuses one install (default: %USERPROFILE%\.devtoolchain).
# ---------------------------------------------------------------------------
$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir    = Split-Path -Parent $ScriptDir
$ToolsDir   = if ($env:DEVTOOLCHAIN_HOME) { $env:DEVTOOLCHAIN_HOME } else { Join-Path $env:USERPROFILE '.devtoolchain' }
$Force      = ($env:FORCE -eq '1')
$Offline    = ($env:OFFLINE -eq '1')
$VersionsFile = Join-Path $ToolsDir 'versions.txt'
$script:CHECK_RC = 0

function Log  { param([string]$m) Write-Host "[setup] $m" -ForegroundColor Blue }
function Ok   { param([string]$m) Write-Host "[ ok ] $m"  -ForegroundColor Green }
function Warn { param([string]$m) Write-Host "[warn] $m"  -ForegroundColor Yellow }
function Fail { param([string]$m) Write-Host "[fail] $m"  -ForegroundColor Red }

# ---------------------------------------------------------------------------
# 1. OS + architecture detection
#    OS:  windows only (this script). Arch: x64 (primary) / arm64.
# ---------------------------------------------------------------------------
$ARCH = switch ($env:PROCESSOR_ARCHITECTURE) {
    'AMD64' { 'x64' }
    'ARM64' { 'arm64' }
    default {
        Fail "Unsupported CPU architecture: $($env:PROCESSOR_ARCHITECTURE) (supported: x64, arm64)"
        exit 1
    }
}
Log "OS: windows   CPU architecture: $ARCH"

# ---------------------------------------------------------------------------
# 2. Helpers
# ---------------------------------------------------------------------------
function Get-Sha256 {
    param([string]$Path)
    (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function New-TempDir {
    $d = Join-Path ([System.IO.Path]::GetTempPath()) ("devtoolchain-" + [System.Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $d -Force | Out-Null
    return $d
}

# Download a URL to a local path (Invoke-WebRequest; PS 5.1 compatible).
function Get-File {
    param([string]$Url, [string]$OutFile)
    Log "Downloading: $Url"
    Invoke-WebRequest -Uri $Url -OutFile $OutFile -UseBasicParsing
}

# Resolve a JSON array of Adoptium assets. Returns objects with
# Link / Checksum / Name for the first (latest GA) entry.
function Get-AdoptiumAsset {
    param([int]$Major, [string]$Os, [string]$Arch)
    $url = "https://api.adoptium.net/v3/assets/latest/$Major/hotspot?architecture=$Arch&image_type=jdk&os=$Os"
    $json = Invoke-RestMethod -Uri $url -UseBasicParsing
    if (-not $json -or $json.Count -eq 0) { return $null }
    $first = $json[0]
    # Prefer the zip "package" (portable); fall back to the msi "installer".
    $pkg = $first.binary.package
    if (-not $pkg -or -not $pkg.link) { $pkg = $first.binary.installer }
    if (-not $pkg -or -not $pkg.link) { return $null }
    [PSCustomObject]@{
        Link     = $pkg.link
        Checksum = $pkg.checksum
        Name     = $pkg.name
        Semver   = $first.version.semver
        Release  = $first.release_name
    }
}

# ---------------------------------------------------------------------------
# 2b. Tool selection — which of {dotnet, jdk, node, python} to install
# ---------------------------------------------------------------------------
$AllTools = @('dotnet', 'jdk', 'node', 'python')

function Normalize-Tool {
    param([string]$t)
    switch -Regex ($t.ToLowerInvariant()) {
        '^(dotnet|\.net|net)$'      { 'dotnet'; break }
        '^(jdk|java)$'              { 'jdk'; break }
        '^(node|nodejs|js|npm)$'    { 'node'; break }
        '^(python|py|python3|uv)$'  { 'python'; break }
        '^(all|\*)$'                { 'all'; break }
        '^(-h|--help|help)$'        { 'help'; break }
        '^$'                        { ''; break }
        default                     { 'unknown' }
    }
}

function Show-Usage {
    @'
Usage: powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 [tool ...]

Install a self-contained dev toolchain into the shared user-level
directory %USERPROFILE%\.devtoolchain (override: $env:DEVTOOLCHAIN_HOME),
shared by every project on this machine.

  tool (one or more, order-independent):
    dotnet    .NET SDK          (aliases: net)
    jdk       JDK (Temurin)     (alias: java)
    node      Node.js + npm     (aliases: nodejs, npm)
    python    Python + uv venv  (aliases: py, uv)
    all       everything        (alias: *)

  No arguments            install ALL tools (default)
  -CheckUpdates, -u       Compare installed versions with upstream and exit
  -Upgrade, -U            Same check, then force-reinstall laggards
  -Help, -h               show this message

Env overrides (optional):
  $env:FORCE=1            Force a clean reinstall of selected tools
  $env:DEVTOOLCHAIN_HOME= Install location (default: %USERPROFILE%\.devtoolchain)
  $env:TOOLS="jdk,node"   Tool list as a comma-separated env var (args win)
  $env:OFFLINE=1          Skip downloads; only validate what is already present
  $env:DOTNET_CHANNEL=    .NET channel (default 10.0)
  $env:JDK_VERSION=       Temurin major line (default 25)
  $env:NODE_VERSION=      Exact Node version, e.g. 26.12.0 (default: latest)
  $env:PYTHON_VERSION=    Exact Python version (default: 3.13)

Examples:
  powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1
  powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 jdk node
  powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 -CheckUpdates
  $env:FORCE=1; powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 jdk
'@ | Write-Host
}

if ($Tools -and ($Tools -contains '-h' -or $Tools -contains '--help' -or $Tools -contains 'help')) {
    Show-Usage; exit 0
}

$SelectedTools = @()
if ($Tools -and $Tools.Count -gt 0) {
    foreach ($arg in $Tools) {
        $t = Normalize-Tool $arg
        switch ($t) {
            'help'    { Show-Usage; exit 0 }
            'all'     { $SelectedTools = $AllTools; break }
            ''        { }
            'unknown' { Fail "Unknown tool: '$arg'  (valid: $($AllTools -join ', '), aliases: java, py, net, all)"; exit 1 }
            default   { $SelectedTools += $t }
        }
    }
} elseif ($env:TOOLS) {
    foreach ($arg in ($env:TOOLS -split ',')) {
        $t = Normalize-Tool $arg.Trim()
        if ($t -eq 'unknown') { Fail "Unknown tool in TOOLS: '$arg' (valid: $($AllTools -join ', '))"; exit 1 }
        if ($t -eq '' -or $t -eq 'all') { continue }
        $SelectedTools += $t
    }
}
if ($SelectedTools.Count -eq 0) { $SelectedTools = $AllTools }
# De-duplicate, preserve canonical order
$SelectedTools = $AllTools | Where-Object { $SelectedTools -contains $_ }

function Test-ToolSelected { param([string]$t) $SelectedTools -contains $t }
Log "Selected tools: $($SelectedTools -join ' ')"

# Default Python line when PYTHON_VERSION is not set (single source of truth).
$DefaultPythonVersion = if ($env:PYTHON_VERSION) { $env:PYTHON_VERSION } else { '3.13' }

New-Item -ItemType Directory -Path $ToolsDir -Force | Out-Null

# ---------------------------------------------------------------------------
# 3. .NET 10 SDK  (via official dotnet-install.ps1, installed into <toolchain>\dotnet)
# ---------------------------------------------------------------------------
function Install-Dotnet {
    $dest = Join-Path $ToolsDir 'dotnet'
    $exe  = Join-Path $dest 'dotnet.exe'
    if ((Test-Path $exe) -and -not $Force) {
        $v = & $exe --version 2>$null
        Ok ".NET SDK already installed ($v)"
        return
    }
    if ($Force) { Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue }
    $channel = if ($env:DOTNET_CHANNEL) { $env:DOTNET_CHANNEL } else { '10.0' }
    Log "Installing .NET SDK (channel $channel) -> $dest"
    $tmp = New-TempDir
    $script = Join-Path $tmp 'dotnet-install.ps1'
    Get-File 'https://dot.net/v1/dotnet-install.ps1' $script
    $env:DOTNET_INSTALL_SKIP_UPDATE_CHECK = '1'
    & powershell -ExecutionPolicy Bypass -File $script -Channel $channel -Architecture $ARCH -InstallDir $dest
    if ($LASTEXITCODE -ne 0) { Fail ".NET install failed (exit $LASTEXITCODE)"; Remove-Item -Recurse -Force $tmp; return }
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    $v = & $exe --version
    Ok ".NET SDK installed: $v"
}

# ---------------------------------------------------------------------------
# 4. JDK 25  (Eclipse Temurin — zip distribution; no installer, no admin rights)
# ---------------------------------------------------------------------------
function Install-Jdk {
    $dest = Join-Path $ToolsDir 'jdk'
    $major = if ($env:JDK_VERSION) { [int]$env:JDK_VERSION } else { 25 }
    $javaExe = Join-Path $dest 'current\bin\java.exe'
    if ((Test-Path $javaExe) -and -not $Force) {
        $v = (& $javaExe -version) 2>&1 | Select-Object -First 1
        Ok "JDK already installed ($v)"
        return
    }
    Log "Resolving latest Temurin JDK $major (windows/$ARCH) via Adoptium API..."
    $asset = Get-AdoptiumAsset -Major $major -Os 'windows' -Arch $ARCH
    if (-not $asset) { Fail "No JDK $major download found for windows/$ARCH"; return }
    # Only the portable zip is supported here; an .msi would need an installer
    # (and possibly admin rights), which violates the "no system writes" goal.
    if ($asset.Name -notlike '*.zip') {
        Fail "Adoptium returned a non-zip asset ($($asset.Name)) — this script only supports the portable zip"; return
    }
    if ($Force) { Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $dest -Force | Out-Null

    $tmp = New-TempDir
    $zip = Join-Path $tmp $asset.Name
    Get-File $asset.Link $zip
    if ($asset.Checksum) {
        $actual = Get-Sha256 $zip
        if ($actual -ne $asset.Checksum.ToLowerInvariant()) {
            Fail "JDK SHA-256 mismatch (expected $($asset.Checksum), got $actual)"
            Remove-Item -Recurse -Force $tmp; return
        }
        Ok 'JDK SHA-256 verified'
    } else {
        Warn 'No checksum in Adoptium response — skipping JDK SHA-256 verification'
    }
    Log 'Extracting JDK zip...'
    # The Temurin zip contains a single versioned directory (e.g. jdk-25.0.5.1+2).
    # Extract into a staging dir first so we can locate it deterministically
    # (rather than globbing $dest, which also holds the `current` junction).
    $stage = Join-Path $dest '_extract'
    if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    Expand-Archive -Path $zip -DestinationPath $stage -Force
    $inner = Get-ChildItem -Path $stage -Directory | Select-Object -First 1
    if (-not $inner) {
        Fail "JDK extraction layout unexpected in $stage"; Get-ChildItem $stage | ForEach-Object { Write-Host $_.Name }
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue; return
    }
    # Move the versioned dir up to $dest so side-by-side versions can coexist.
    # Use -LiteralPath: the JDK dir name contains '+' (jdk-25.0.5.1+2), which
    # is fine for -Path but -LiteralPath is unambiguous and future-proof.
    $target = Join-Path $dest $inner.Name
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
    Move-Item -LiteralPath $inner.FullName -Destination $target
    Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue
    $current = Join-Path $dest 'current'
    if (Test-Path -LiteralPath $current) { Remove-Item -LiteralPath $current -Recurse -Force }
    # Directory junction (works without admin rights, unlike a symlink).
    New-Item -ItemType Junction -Path $current -Target $target | Out-Null
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    $v = (& (Join-Path $current 'bin\java.exe') -version) 2>&1 | Select-Object -First 1
    Ok "JDK installed: $v"
}

# ---------------------------------------------------------------------------
# 5. Node.js  (latest official win-x64 zip, or a pinned version via NODE_VERSION)
# ---------------------------------------------------------------------------
function Install-Node {
    $dest = Join-Path $ToolsDir 'node'
    $nodeExe = Join-Path $dest 'current\node.exe'
    if ((Test-Path $nodeExe) -and -not $Force) {
        $v = & $nodeExe --version
        Ok "Node.js already installed ($v)"
        return
    }
    $ver = $null
    if ($env:NODE_VERSION) {
        $ver = 'v' + $env:NODE_VERSION.TrimStart('v')
    } else {
        Log 'Resolving latest stable Node.js version from nodejs.org...'
        $index = Invoke-RestMethod -Uri 'https://nodejs.org/dist/index.json' -UseBasicParsing
        # Prefer the newest STABLE entry (lts != false); fall back to the first.
        $stable = $index | Where-Object { $_.lts -and $_.lts -ne $false } | Select-Object -First 1
        if ($stable) { $ver = $stable.version } else { $ver = $index[0].version }
    }
    if (-not $ver) { Fail 'Could not resolve latest Node version'; return }
    Log "Installing Node.js $ver -> $dest"
    if ($Force) { Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $dest -Force | Out-Null

    $fname = "node-$ver-win-$ARCH.zip"
    $url = "https://nodejs.org/dist/$ver/$fname"
    $tmp = New-TempDir
    $zip = Join-Path $tmp $fname
    try {
        Get-File $url $zip
    } catch {
        Fail "Could not download Node.js $ver for win-$ARCH (does this build exist?)"; return
    }
    # Verify against the official SHASUMS256.txt (best effort).
    try {
        $sums = Invoke-RestMethod -Uri "https://nodejs.org/dist/$ver/SHASUMS256.txt" -UseBasicParsing
        $line = $sums | Where-Object { ($_ -split '\s+')[1] -eq $fname } | Select-Object -First 1
        if ($line) {
            $expected = ($line -split '\s+')[0].ToLowerInvariant()
            $actual = Get-Sha256 $zip
            if ($actual -ne $expected) {
                Fail "Node.js SHA-256 mismatch (expected $expected, got $actual)"
                Remove-Item -Recurse -Force $tmp; return
            }
            Ok 'Node.js SHA-256 verified'
        } else {
            Warn "No checksum entry for $fname — skipping Node.js SHA-256 verification"
        }
    } catch {
        Warn 'Could not fetch SHASUMS256.txt — skipping Node.js SHA-256 verification'
    }
    Log 'Extracting Node.js zip...'
    # IMPORTANT: unlike the .tar.xz/.tar.gz builds, the Windows .zip has NO
    # wrapping directory — node.exe / npm.cmd / ... sit at the archive root.
    # Extract into a versioned subdirectory so the `current` junction can
    # point at it (and so side-by-side versions can coexist).
    $stage = Join-Path $dest "node-$ver-win-$ARCH"
    if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    Expand-Archive -Path $zip -DestinationPath $stage -Force
    $nodeExe = Join-Path $stage 'node.exe'
    if (-not (Test-Path $nodeExe)) {
        Fail "Node.js extraction layout unexpected in $stage"; Get-ChildItem $stage | ForEach-Object { Write-Host $_.Name }
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue; return
    }
    $current = Join-Path $dest 'current'
    if (Test-Path -LiteralPath $current) { Remove-Item -LiteralPath $current -Recurse -Force }
    New-Item -ItemType Junction -Path $current -Target $stage | Out-Null
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    $v = & (Join-Path $current 'node.exe') --version
    $npmv = & (Join-Path $current 'npm.cmd') --version
    Ok "Node.js installed: $v (npm $npmv)"
}

# ---------------------------------------------------------------------------
# 6. Python  (managed by `uv` — self-contained interpreter + default venv)
#    * uv is installed into <toolchain>\uv  (single static binary)
#    * uv manages Python interpreters in <toolchain>\python (UV_PYTHON_INSTALL_DIR)
#    * a default virtualenv is created at <toolchain>\python\.venv and exposed
#      via the `python\current` junction — `venvswitch <name>` re-points it
# ---------------------------------------------------------------------------
function Install-Python {
    $dest   = Join-Path $ToolsDir 'python'
    $uvDir  = Join-Path $ToolsDir 'uv'
    $uvbin  = Join-Path $uvDir 'uv.exe'
    $want   = $env:PYTHON_VERSION
    # NOTE: uv's own data (downloaded interpreters, cache) lives under
    # UV_PYTHON_INSTALL_DIR = <toolchain>\python, set below — NOT inside $uvDir.

    # 6a. Ensure `uv` itself is present.
    #     The official installer may place the binary at $uvDir\uv.exe (newer)
    #     or $uvDir\bin\uv.exe (older). Normalise to $uvDir\uv.exe so the rest
    #     of the script can rely on a single path (mirrors setup.sh).
    if ($Force) { Remove-Item -Recurse -Force $uvDir -ErrorAction SilentlyContinue }
    if (-not (Test-Path $uvbin) -and -not (Test-Path (Join-Path $uvDir 'bin\uv.exe'))) {
        Log "Installing uv (Python package manager) -> $uvDir"
        $tmp = New-TempDir
        $script = Join-Path $tmp 'uv-installer.ps1'
        Get-File 'https://astral.sh/uv/install.ps1' $script
        # UV_INSTALL_DIR: place the binary in the toolchain dir.
        # UV_NO_MODIFY_PATH: never touch the user PATH / registry (design goal).
        $env:UV_INSTALL_DIR = $uvDir
        $env:UV_NO_MODIFY_PATH = '1'
        & powershell -ExecutionPolicy Bypass -File $script
        if ($LASTEXITCODE -ne 0) {
            Fail "uv install failed (exit $LASTEXITCODE)"; Remove-Item -Recurse -Force $tmp; return
        }
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    }
    # Normalise: if the binary landed in bin\, move it up one level.
    if ((Test-Path (Join-Path $uvDir 'bin\uv.exe')) -and -not (Test-Path $uvbin)) {
        New-Item -ItemType Directory -Path $uvDir -Force | Out-Null
        Move-Item -Force (Join-Path $uvDir 'bin\uv.exe') $uvbin
        if (Test-Path (Join-Path $uvDir 'bin\uvx.exe')) {
            Move-Item -Force (Join-Path $uvDir 'bin\uvx.exe') (Join-Path $uvDir 'uvx.exe')
        }
    }
    if (-not (Test-Path $uvbin)) { Fail "uv install layout unexpected in $uvDir"; return }
    $env:PATH = "$uvDir;$env:PATH"
    $env:UV_PYTHON_INSTALL_DIR = $dest
    $uvv = & $uvbin --version
    Ok "uv: $uvv"

    # 6b. Ensure a Python interpreter is available (managed by uv).
    if (-not $want) { $want = $DefaultPythonVersion }
    Log "Ensuring uv-managed Python $want is available..."
    & $uvbin python install $want | Out-Null
    $pyver = & $uvbin python find $want 2>$null
    if (-not $pyver) { Fail "Could not provision a Python interpreter via uv (wanted: $want)"; return }
    Ok "Python interpreter: $(& $pyver --version 2>&1)  ->  $pyver"

    # 6c. Default virtualenv  (<toolchain>\python\.venv  <-  python\current)
    $venv = Join-Path $dest '.venv'
    $cur  = Join-Path $dest 'current'
    $venvPy = Join-Path $venv 'Scripts\python.exe'
    if ((-not (Test-Path $venvPy)) -or $Force) {
        Log "Creating default virtualenv -> $venv"
        $env:VIRTUAL_ENV = ''
        & $uvbin venv --python $pyver $venv
        if ($LASTEXITCODE -ne 0) { Fail "Failed to create default venv"; return }
    }
    # Re-point `current` at .venv (idempotent; safe when already correct).
    if (Test-Path -LiteralPath $cur) { Remove-Item -LiteralPath $cur -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Junction -Path $cur -Target $venv | Out-Null
    $pv = & $venvPy --version 2>&1
    Ok "Default venv ready: $cur  ($pv)"
}

# ---------------------------------------------------------------------------
# 6.5. Upstream comparison — detect tools that are behind upstream
# ---------------------------------------------------------------------------
function Get-UpstreamDotnet {
    $ch = if ($env:DOTNET_CHANNEL) { $env:DOTNET_CHANNEL } else { '10.0' }
    try {
        $j = Invoke-RestMethod -Uri "https://builds.dotnet.microsoft.com/dotnet/release-metadata/$ch/releases.json" -UseBasicParsing -TimeoutSec 15
        $sdk = $j.'latest-sdk'
        if (-not $sdk) { return $null }
        $rt = $j.'latest-release'
        $sec = if ($j.'latest-release-security') { '  [security release]' } else { '' }
        return "$ch | SDK $sdk (runtime $rt)$sec"
    } catch { return $null }
}

function Get-UpstreamJdk {
    $major = if ($env:JDK_VERSION) { [int]$env:JDK_VERSION } else { 25 }
    $asset = Get-AdoptiumAsset -Major $major -Os 'windows' -Arch $ARCH
    if (-not $asset) { return $null }
    return "Temurin $($asset.Semver) (major $major)"
}

function Get-UpstreamNode {
    if ($env:NODE_VERSION) { return "pinned $($env:NODE_VERSION.TrimStart('v')) (locked by NODE_VERSION)" }
    try {
        $index = Invoke-RestMethod -Uri 'https://nodejs.org/dist/index.json' -UseBasicParsing -TimeoutSec 15
        $stable = $index | Where-Object { $_.lts -and $_.lts -ne $false } | Select-Object -First 1
        if ($stable) { return "$($stable.version) (stable)" }
        return "$($index[0].version) (stable)"
    } catch { return $null }
}

function Get-UpstreamPython {
    if ($env:PYTHON_VERSION) { return "pinned $env:PYTHON_VERSION (locked by PYTHON_VERSION)" }
    # Ask uv itself which patch it would install for the requested line —
    # this is the authoritative answer and avoids the unreliable python.org API.
    try {
        $uvbin = Join-Path $ToolsDir 'uv\uv.exe'
        if (Test-Path $uvbin) {
            $env:UV_PYTHON_INSTALL_DIR = Join-Path $ToolsDir 'python'
            $found = & $uvbin python find "$DefaultPythonVersion" 2>$null
            if ($found -and ($found -match '(\d+\.\d+\.\d+)')) {
                return "CPython $($Matches[1]) (uv-managed)"
            }
        }
    } catch { }
    # Fallback: report the requested line (uv resolves the latest patch itself).
    return "CPython $DefaultPythonVersion.x (latest patch)"
}

# Portable version comparison: returns $true if $a < $b.
function Test-VersionLess {
    param([string]$a, [string]$b)
    if (-not $a -or -not $b -or $a -eq $b) { return $false }
    $pa = $a -split '\.'
    $pb = $b -split '\.'
    $n = [Math]::Max($pa.Count, $pb.Count)
    for ($i = 0; $i -lt $n; $i++) {
        $na = if ($i -lt $pa.Count) { ($pa[$i] -replace '[^0-9].*$','') } else { '0' }
        $nb = if ($i -lt $pb.Count) { ($pb[$i] -replace '[^0-9].*$','') } else { '0' }
        if (-not $na) { $na = '0' }
        if (-not $nb) { $nb = '0' }
        $ia = [int]$na; $ib = [int]$nb
        if ($ia -lt $ib) { return $true }
        if ($ia -gt $ib) { return $false }
    }
    return [string]::CompareOrdinal($a, $b) -lt 0
}

# Compare one tool; sets $script:C_INSTALLED / C_UPSTREAM / C_STATUS.
function Compare-Tool {
    param([string]$t)
    $script:C_STATUS = 'unknown'
    $inst = ''; $up = ''
    switch ($t) {
        'dotnet' {
            $exe = Join-Path $ToolsDir 'dotnet\dotnet.exe'
            if (Test-Path $exe) { $inst = (& $exe --version 2>$null) }
            $up = Get-UpstreamDotnet
        }
        'jdk' {
            $exe = Join-Path $ToolsDir 'jdk\current\bin\java.exe'
            if (Test-Path $exe) { $inst = ((& $exe -version) 2>&1 | Select-Object -First 1) }
            $up = Get-UpstreamJdk
        }
        'node' {
            $exe = Join-Path $ToolsDir 'node\current\node.exe'
            if (Test-Path $exe) { $inst = (& $exe --version 2>$null) }
            $up = Get-UpstreamNode
        }
        'python' {
            $exe = Join-Path $ToolsDir 'python\current\Scripts\python.exe'
            if (Test-Path $exe) { $inst = (& $exe --version 2>&1) }
            $up = Get-UpstreamPython
        }
    }
    if (-not $inst) {
        $script:C_STATUS = 'absent'; $script:C_INSTALLED = '(not installed)'; $script:C_UPSTREAM = $up; return
    }
    if (-not $up) {
        $script:C_STATUS = 'unknown'; $script:C_INSTALLED = $inst; $script:C_UPSTREAM = '(upstream query failed)'; return
    }
    $script:C_INSTALLED = $inst; $script:C_UPSTREAM = $up
    switch ($t) {
        'dotnet' {
            $upminor = if ($up -match '(\d+\.\d+\.\d+)') { $Matches[1] } else { $null }
            if ($upminor) {
                $cur = ($inst -split ' ')[0]
                $script:C_STATUS = if (Test-VersionLess $cur $upminor) { 'behind' } else { 'ok' }
            }
        }
        'jdk' {
            $cv = if ($inst -match '(\d+\.\d+\.\d+)') { $Matches[1] } else { $null }
            $uvv = if ($up -match '(\d+\.\d+\.\d+)') { $Matches[1] } else { $null }
            if ($cv -and $uvv) {
                $script:C_STATUS = if (Test-VersionLess $cv $uvv) { 'behind' } else { 'ok' }
            }
        }
        'node' {
            $cv = $inst.TrimStart('v').Trim()
            $uvv = if ($up -match '(\d+\.\d+\.\d+)') { $Matches[1] } else { $null }
            if ($cv -and $uvv) {
                $script:C_STATUS = if (Test-VersionLess $cv $uvv) { 'behind' } else { 'ok' }
            }
        }
        'python' {
            $cv = if ($inst -match '(\d+\.\d+\.\d+)') { $Matches[1] } else { $null }
            $uvv = if ($up -match '(\d+\.\d+\.\d+)') { $Matches[1] } else { $null }
            if ($cv -and $uvv) {
                $script:C_STATUS = if (Test-VersionLess $cv $uvv) { 'behind' } else { 'ok' }
            } else {
                # Upstream is a line-only label (e.g. "3.13.x") — cannot compare
                # numerically, so treat as "ok" rather than falsely flagging.
                $script:C_STATUS = 'ok'
            }
        }
    }
}

# UTC timestamp in ISO-8601. `Get-Date -AsUTC` only exists on PowerShell 6+,
# so derive it manually to stay compatible with Windows PowerShell 5.1.
function Get-UtcStamp {
    ([DateTime]::UtcNow).ToString('yyyy-MM-ddTHH:mm:ssZ')
}

# NOTE: these functions communicate their result via $script:CHECK_RC rather
# than `return`, because PowerShell would otherwise fold every Write-Host /
# pipeline value into the return value and corrupt the exit code.
function Invoke-CheckUpdates {
    Write-Host ''
    Write-Host " Upstream version check  ($(Get-UtcStamp))" -ForegroundColor White
    $lag = @()
    foreach ($t in $SelectedTools) {
        Compare-Tool $t
        switch ($script:C_STATUS) {
            'ok'      { Write-Host ("  [OK]     {0,-8} installed: {1}" -f $t, $script:C_INSTALLED); Write-Host ("                   latest:    {0}" -f $script:C_UPSTREAM) }
            'behind'  { Write-Host ("  [BEHIND] {0,-8} installed: {1}" -f $t, $script:C_INSTALLED) -ForegroundColor Red; Write-Host ("                   latest:    {0}   <- BEHIND UPSTREAM" -f $script:C_UPSTREAM); $lag += $t }
            'unknown' { Write-Host ("  [?]      {0,-8} installed: {1}" -f $t, $script:C_INSTALLED) -ForegroundColor Yellow; Write-Host ("                   latest:    {0}   <- could not verify upstream" -f $script:C_UPSTREAM) }
            'absent'  { Write-Host ("  [?]      {0,-8} installed: {1}" -f $t, $script:C_INSTALLED) -ForegroundColor Yellow; Write-Host ("                   latest:    {0}   <- not installed here" -f $script:C_UPSTREAM); $lag += $t }
        }
    }
    if ($lag.Count -eq 0) {
        Write-Host ''
        Ok 'All selected tools are up to date with upstream.'
        $script:CHECK_RC = 0
        return
    }
    Write-Host ''
    Log "$($lag.Count) tool(s) lagging upstream: $($lag -join ' ')"
    if ($Upgrade) {
        Log "-Upgrade: force-reinstalling $($lag -join ' ')..."
        $env:FORCE = '1'
        foreach ($t in $lag) {
            switch ($t) {
                'dotnet' { Install-Dotnet }
                'jdk'    { Install-Jdk }
                'node'   { Install-Node }
                'python' { Install-Python }
            }
        }
        $env:FORCE = ''
        Invoke-CheckUpdatesQuiet
        return
    }
    Log "To fix, run:  `$env:FORCE=1; powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 $($lag -join ' ')"
    $script:CHECK_RC = 1
}

function Invoke-CheckUpdatesQuiet {
    $still = 0
    foreach ($t in $SelectedTools) {
        Compare-Tool $t
        if ($script:C_STATUS -eq 'behind' -or $script:C_STATUS -eq 'absent') {
            Write-Host ("  [X] {0,-8} still {1}: {2} (latest: {3})" -f $t, $script:C_STATUS, $script:C_INSTALLED, $script:C_UPSTREAM) -ForegroundColor Red
            $still = 1
        }
    }
    $script:CHECK_RC = $still
}

# ---------------------------------------------------------------------------
# 7. Run selected tools (unless OFFLINE), then rewrite the manifest
# ---------------------------------------------------------------------------
if ($CheckUpdates -or $Upgrade) {
    if ($Offline) { Fail '--check-updates/--upgrade need network access; OFFLINE=1 is set.'; exit 2 }
    $script:CHECK_RC = 0
    Invoke-CheckUpdates
    exit $script:CHECK_RC
}

if ($Offline) {
    Warn 'OFFLINE=1 — skipping downloads. Only validating existing installs.'
} else {
    if (Test-ToolSelected 'dotnet') { Install-Dotnet }
    if (Test-ToolSelected 'jdk')    { Install-Jdk }
    if (Test-ToolSelected 'node')   { Install-Node }
    if (Test-ToolSelected 'python') { Install-Python }
}

# Rewrite the manifest from scratch based on what's actually on disk.
$manifest = @()
$manifest += '# Portable toolchain manifest — generated by setup.ps1'
$manifest += "# workspace: $RootDir"
$manifest += "# arch: $ARCH   date: $(Get-UtcStamp)   selected: $($SelectedTools -join ' ')"
$manifest += ''
$dotnetExe = Join-Path $ToolsDir 'dotnet\dotnet.exe'
if (Test-Path $dotnetExe) { $manifest += "dotnet=$(& $dotnetExe --version 2>$null)" }
$javaExe = Join-Path $ToolsDir 'jdk\current\bin\java.exe'
if (Test-Path $javaExe) { $manifest += "jdk=$((& $javaExe -version) 2>&1 | Select-Object -First 1)" }
$nodeExe = Join-Path $ToolsDir 'node\current\node.exe'
if (Test-Path $nodeExe) { $manifest += "node=$(& $nodeExe --version 2>$null)" }
$pyExe = Join-Path $ToolsDir 'python\current\Scripts\python.exe'
if (Test-Path $pyExe) { $manifest += "python=$(& $pyExe --version 2>&1)" }
$uvExe = Join-Path $ToolsDir 'uv\uv.exe'
if (Test-Path $uvExe) { $manifest += "uv=$(& $uvExe --version 2>$null)" }
Set-Content -Path $VersionsFile -Value $manifest -Encoding UTF8

Write-Host ''
Ok "Toolchain ready under: $ToolsDir  (this run: $($SelectedTools -join ' '))"
Log 'Activate with:  .\toolchain\activate.ps1   (or activate.bat in cmd.exe)'
Log "Verify with:    powershell -ExecutionPolicy Bypass -File toolchain\verify.ps1 $($SelectedTools -join ' ')"
