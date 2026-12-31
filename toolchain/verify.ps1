#Requires -Version 5.1
<#
.SYNOPSIS
    verify.ps1 — Report the installed toolchain versions (existence + versions).

.DESCRIPTION
    Usage:
        powershell -ExecutionPolicy Bypass -File toolchain\verify.ps1 [tool ...] [--check-updates]

    tool is one of: dotnet|jdk|node|python  (aliases: java, py, net)
        e.g.  powershell -ExecutionPolicy Bypass -File toolchain\verify.ps1 jdk python

    No arguments -> verify everything.
    --check-updates  Also compare installed versions against upstream releases
                     (network required; exit 1 if behind).
    -Help, -h        Show this usage.
    $env:TOOLS="jdk,node"  Env form of the tool list (args win).
#>
[CmdletBinding()]
param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Tools
)

# NOTE: no Set-StrictMode — optional env vars ($env:DEVTOOLCHAIN_HOME,
# $env:TOOLS) are read throughout and are unset on most machines.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Toolchain lives in the shared user-level dir (default: %USERPROFILE%\.devtoolchain).
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ToolsDir  = if ($env:DEVTOOLCHAIN_HOME) { $env:DEVTOOLCHAIN_HOME } else { Join-Path $env:USERPROFILE '.devtoolchain' }

$script:pass = 0
$script:fail = 0
function Report {
    param([string]$Name, [bool]$Ok, [string]$Version)
    if ($Ok) {
        Write-Host "  [OK] $Name" -ForegroundColor Green
        $script:pass++
    } else {
        Write-Host "  [X] $Name" -ForegroundColor Red
        $script:fail++
    }
    if ($Version) { Write-Host "      $Version" }
}

# --- Tool selection (same aliases as setup.ps1) ----------------------------
$AllTools = @('dotnet', 'jdk', 'node', 'python')

function Normalize-Tool {
    param([string]$t)
    switch -Regex ($t.ToLowerInvariant()) {
        '^(dotnet|\.net|net)$'      { 'dotnet'; break }
        '^(jdk|java)$'              { 'jdk'; break }
        '^(node|nodejs|js|npm)$'    { 'node'; break }
        '^(python|py|python3|uv)$'  { 'python'; break }
        '^(all|\*)$'                { 'all'; break }
        '^$'                        { ''; break }
        default                     { 'unknown' }
    }
}

function Show-Usage {
    @'
Usage: powershell -ExecutionPolicy Bypass -File toolchain\verify.ps1 [tool ...] [--check-updates]

Report the installed toolchain versions (existence + versions).

  tool (one or more, order-independent):
    dotnet    .NET SDK          (aliases: net)
    jdk       JDK (Temurin)     (alias: java)
    node      Node.js + npm     (aliases: nodejs, npm)
    python    Python + uv venv  (aliases: py, uv)
    all       everything        (alias: *)

  No arguments            verify ALL tools (default)
  --check-updates, -u     Also compare installed versions against upstream
                          releases (network required; exit 1 if behind)
  -Help, -h, help         show this message

Env overrides (optional):
  $env:DEVTOOLCHAIN_HOME=  Toolchain location (default: %USERPROFILE%\.devtoolchain)
  $env:TOOLS="jdk,node"    Tool list as a comma-separated env var (args win)
'@ | Write-Host
}

$CheckUpdates = $false
$Selected = @()
if ($Tools -and $Tools.Count -gt 0) {
    foreach ($arg in $Tools) {
        $lower = $arg.ToLowerInvariant()
        if ($lower -eq '--check-updates' -or $lower -eq '-u') { $CheckUpdates = $true; continue }
        if ($lower -eq '-h' -or $lower -eq '--help' -or $lower -eq 'help') { Show-Usage; exit 0 }
        $t = Normalize-Tool $arg
        switch ($t) {
            'all'     { $Selected = $AllTools; break }
            ''        { }
            'unknown' { Write-Host "Unknown tool: '$arg' (valid: $($AllTools -join ', '), aliases: java, py, net, all)" -ForegroundColor Red; exit 2 }
            default   { $Selected += $t }
        }
    }
} elseif ($env:TOOLS) {
    foreach ($arg in ($env:TOOLS -split ',')) {
        $t = Normalize-Tool $arg.Trim()
        if ($t -eq 'unknown') { Write-Host "Unknown tool in TOOLS: '$arg' (valid: $($AllTools -join ', '))" -ForegroundColor Red; exit 2 }
        if ($t -eq '' -or $t -eq 'all') { continue }
        $Selected += $t
    }
}
if ($Selected.Count -eq 0) { $Selected = $AllTools }
# De-duplicate, preserve canonical order
$Selected = $AllTools | Where-Object { $Selected -contains $_ }

Write-Host '===================================================================='
Write-Host " Portable toolchain verification  (checking: $($Selected -join ' '))"
Write-Host '===================================================================='

function Test-Selected { param([string]$t) $Selected -contains $t }

if (Test-Selected 'dotnet') {
    $exe = Join-Path $ToolsDir 'dotnet\dotnet.exe'
    if (Test-Path $exe) {
        $out = & $exe --version 2>&1
        $sdks = & $exe --list-sdks 2>$null | Select-Object -Last 1
        Report '.NET SDK' $true "$out (SDKs: $sdks)"
    } else {
        Report '.NET SDK' $false 'not installed (run: powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 dotnet)'
    }
}

if (Test-Selected 'jdk') {
    $exe = Join-Path $ToolsDir 'jdk\current\bin\java.exe'
    if (Test-Path $exe) {
        $out = ((& $exe -version) 2>&1 | Select-Object -First 1)
        $javac = (& (Join-Path $ToolsDir 'jdk\current\bin\javac.exe') -version 2>&1)
        Report 'JDK (Temurin)' $true "$out | $javac"
    } else {
        Report 'JDK (Temurin)' $false 'not installed (run: powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 jdk)'
    }
}

if (Test-Selected 'node') {
    $exe = Join-Path $ToolsDir 'node\current\node.exe'
    if (Test-Path $exe) {
        $out = & $exe --version 2>&1
        $npmv = & (Join-Path $ToolsDir 'node\current\npm.cmd') --version 2>&1
        Report 'Node.js' $true "$out (npm $npmv)"
    } else {
        Report 'Node.js' $false 'not installed (run: powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 node)'
    }
}

if (Test-Selected 'python') {
    $exe = Join-Path $ToolsDir 'python\current\Scripts\python.exe'
    if (Test-Path $exe) {
        $out = & $exe --version 2>&1
        $cur = Join-Path $ToolsDir 'python\current'
        $active = 'none'
        if (Test-Path $cur) {
            $item = Get-Item $cur -Force
            if ($item.Target) { $active = $item.Target | Split-Path -Leaf }
        }
        Report 'Python (venv)' $true "$out  [active venv: $active]"
    } else {
        Report 'Python (venv)' $false 'not installed (run: powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 python)'
    }

    $uvexe = Join-Path $ToolsDir 'uv\uv.exe'
    if (Test-Path $uvexe) {
        Report 'uv (Python manager)' $true (& $uvexe --version 2>&1)
    } else {
        Report 'uv (Python manager)' $false 'not installed (run: powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 python)'
    }
}

# --- Optional: upstream comparison (delegates to setup.ps1) ---------------
# setup.ps1 exposes -CheckUpdates as a *switch*, so we must pass `-CheckUpdates`
# (not the bash-style `--check-updates`). We dot-source it in a child PowerShell
# and read the exit code it sets.
if ($CheckUpdates) {
    $setupPs1 = Join-Path $ScriptDir 'setup.ps1'
    $toolArgs = ($Selected | ForEach-Object { "'$_'" }) -join ','
    $cmd = ". '$setupPs1' -CheckUpdates; exit `$global:LASTEXITCODE"
    # Pass the tool list through the TOOLS env var (setup.ps1 honours it).
    $env:TOOLS = $toolArgs
    & powershell -NoProfile -ExecutionPolicy Bypass -Command $cmd
    $rc = $LASTEXITCODE
    if ($rc -ne 0) {
        Write-Host ''
        Write-Host ' Upstream check: at least one tool is behind.' -ForegroundColor Red
        Write-Host " Suggested: `$env:FORCE=1; powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1 -Upgrade $($Selected -join ' ')"
        exit 1
    }
}

Write-Host '--------------------------------------------------------------------'
if ($script:fail -eq 0) {
    Write-Host " All $($script:pass) tools OK." -ForegroundColor Green
    Write-Host ' Try a sample project:  cd sample; see sample\README.md'
    exit 0
} else {
    Write-Host " $($script:fail) tool(s) missing or failed." -ForegroundColor Yellow
    exit 1
}
