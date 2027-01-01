#Requires -Version 5.1
<#
.SYNOPSIS
    activate.ps1 — Load the portable toolchain into the CURRENT PowerShell session.

.DESCRIPTION
    This prepends the SHARED user-level toolchain (%USERPROFILE%\.devtoolchain;
    override with $env:DEVTOOLCHAIN_HOME) to PATH and sets JAVA_HOME /
    DOTNET_ROOT / NPM-style Node env / Python (uv) env. It never modifies the
    registry or the user PATH; every project on this machine shares the same
    toolchain. One-time install for a new machine:
        powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1

    IMPORTANT: dot-source this script so the environment applies to your
    current session:
        . .\toolchain\activate.ps1

    Python virtualenv helpers (after activating):
        venvnew <name> [python]   Create a new venv under the toolchain's python\ dir
        venvlist                  List all venvs and mark the active one
        venvswitch <name>         Switch the active venv (re-points python\current)

    To leave the environment:  deactivate
#>

$ErrorActionPreference = 'SilentlyContinue'

# Toolchain location: shared user-level dir (default: %USERPROFILE%\.devtoolchain).
$PC_TOOLS = if ($env:DEVTOOLCHAIN_HOME) { $env:DEVTOOLCHAIN_HOME } else { Join-Path $env:USERPROFILE '.devtoolchain' }

if (-not (Test-Path $PC_TOOLS)) {
    Write-Host "[toolchain] $PC_TOOLS not found — install first:"
    Write-Host "[toolchain]   powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1"
}

# --- Remember the original environment so `deactivate` can restore it ------
# Captured as a snapshot (not just PATH) so deactivate can also undo any
# variable that activate.ps1 set but that did not exist before.
$script:_PC_ORIG_PATH = $env:PATH
$script:_PC_ORIG_ENV = @{}
foreach ($n in 'JAVA_HOME','DOTNET_ROOT','DOTNET_CLI_TELEMETRY_OPTOUT','NPM_CONFIG_PREFIX','VIRTUAL_ENV','UV_PYTHON_INSTALL_DIR') {
    if (Test-Path "Env:$n") { $script:_PC_ORIG_ENV[$n] = (Get-Item "Env:$n").Value }
}

# --- Build PATH (prepend toolchain ahead of any system versions) -----------
$PC_NEWPATH = @()
$dotnetDir = Join-Path $PC_TOOLS 'dotnet'
$jdkBin    = Join-Path $PC_TOOLS 'jdk\current\bin'
$nodeBin   = Join-Path $PC_TOOLS 'node\current'
$uvBin     = Join-Path $PC_TOOLS 'uv'
$pyBin     = Join-Path $PC_TOOLS 'python\current\Scripts'
if (Test-Path $dotnetDir) { $PC_NEWPATH += $dotnetDir }
if (Test-Path $jdkBin)    { $PC_NEWPATH += $jdkBin }
if (Test-Path $nodeBin)   { $PC_NEWPATH += $nodeBin }
if (Test-Path $uvBin)     { $PC_NEWPATH += $uvBin }
if (Test-Path $pyBin)     { $PC_NEWPATH += $pyBin }
if ($PC_NEWPATH.Count -gt 0) {
    $env:PATH = ($PC_NEWPATH -join ';') + ';' + $env:PATH
}

# --- JAVA_HOME (required by many Java build tools) -------------------------
$jdkDir = Join-Path $PC_TOOLS 'jdk\current'
if (Test-Path $jdkDir) {
    $env:JAVA_HOME = $jdkDir
    $env:PATH = (Join-Path $jdkDir 'bin') + ';' + $env:PATH
}

# --- .NET: point runtime resolution at our local install -------------------
if (Test-Path $dotnetDir) {
    $env:DOTNET_ROOT = $dotnetDir
    # Keep first-run experience quiet inside CI/automation.
    if (-not $env:DOTNET_CLI_TELEMETRY_OPTOUT) { $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1' }
}

# --- Node.js: mark npm to use the local prefix -----------------------------
$nodeDir = Join-Path $PC_TOOLS 'node\current'
if (Test-Path $nodeDir) {
    $env:NPM_CONFIG_PREFIX = $nodeDir
}

# --- Python (uv-managed): activate the current venv ------------------------
$uvDir = Join-Path $PC_TOOLS 'uv'
if (Test-Path $uvDir) {
    $env:UV_PYTHON_INSTALL_DIR = Join-Path $PC_TOOLS 'python'
    $env:PATH = $uvDir + ';' + $env:PATH
}
$pyCurrent = Join-Path $PC_TOOLS 'python\current'
if (Test-Path $pyCurrent) {
    $env:VIRTUAL_ENV = $pyCurrent
    $env:PATH = (Join-Path $pyCurrent 'Scripts') + ';' + $env:PATH
}
# (Get-ActiveVenvName is defined below and used by the banner at the end.)

# --- Python virtualenv helpers ---------------------------------------------
# All venvs live under %USERPROFILE%\.devtoolchain\python\<name>. `current` is
# a junction to the active one. Switching is instant: it just re-points the
# junction and fixes VIRTUAL_ENV / PATH in the current session.

# Resolve the name that `python\current` points at. `Get-Item .Target` is the
# reliable way to read a junction's target on Windows PowerShell 5.1.
function Get-ActiveVenvName {
    $cur = Join-Path $PC_TOOLS 'python\current'
    if (-not (Test-Path $cur)) { return 'none' }
    $item = Get-Item $cur -Force
    if ($item.Target) { return ($item.Target | Split-Path -Leaf) }
    return 'none'
}

function venvnew {
    param([Parameter(Mandatory)][string]$Name, [string]$PythonSpec)
    $venv = Join-Path $PC_TOOLS "python\$Name"
    $uvbin = Join-Path $PC_TOOLS 'uv\uv.exe'
    if (-not (Test-Path $uvbin)) {
        Write-Host '[venv] uv not found — run: powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1'
        return
    }
    if (Test-Path $venv) {
        Write-Host "[venv] '$Name' already exists — switching to it."
        venvswitch $Name; return
    }
    # NOTE: do NOT name a local variable `$args` — that is PowerShell's
    # automatic argument array and shadowing it inside a function is a bug farm.
    $uvArgs = @('venv', $venv)
    if ($PythonSpec) { $uvArgs += @('--python', $PythonSpec) }
    $env:UV_PYTHON_INSTALL_DIR = Join-Path $PC_TOOLS 'python'
    & $uvbin @uvArgs
    if ($LASTEXITCODE -ne 0) { Write-Host "[venv] failed to create venv '$Name'"; return }
    venvswitch $Name
    Write-Host "[venv] created and activated: $Name"
}

function venvswitch {
    param([Parameter(Mandatory)][string]$Name)
    $venv = Join-Path $PC_TOOLS "python\$Name"
    $venvPy = Join-Path $venv 'Scripts\python.exe'
    if (-not (Test-Path $venvPy)) {
        Write-Host "[venv] venv '$Name' not found (see: venvlist)"; return
    }
    $cur = Join-Path $PC_TOOLS 'python\current'
    if (Test-Path -LiteralPath $cur) { Remove-Item -LiteralPath $cur -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Junction -Path $cur -Target $venv | Out-Null
    $env:VIRTUAL_ENV = $venv
    # Put this venv's Scripts first (drop any stale venv bins we added).
    $env:PATH = ($env:PATH -split ';' | Where-Object { $_ -ne (Join-Path $PC_TOOLS 'python\current\Scripts') }) -join ';'
    $env:PATH = (Join-Path $venv 'Scripts') + ';' + $env:PATH
    # Refresh the prompt prefix to the new venv name (rebuild from the saved
    # original so repeated switches never stack prefixes).
    if ($Prompt -is [string] -and $Prompt.Length -gt 0) {
        if ($script:_PC_ORIG_PROMPT) {
            $Prompt = "($Name) $script:_PC_ORIG_PROMPT"
        } else {
            $script:_PC_ORIG_PROMPT = $Prompt
            $Prompt = "($Name) $Prompt"
        }
    }
    $pv = & $venvPy --version 2>&1
    Write-Host "[venv] switched to: $Name  ($pv)"
}

function venvlist {
    $pyDir = Join-Path $PC_TOOLS 'python'
    $active = Get-ActiveVenvName
    Write-Host "Python venvs under $pyDir  (active: $active)"
    Get-ChildItem -Path $pyDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $name = $_.Name
        $py = Join-Path $_.FullName 'Scripts\python.exe'
        $cfg = Join-Path $_.FullName 'pyvenv.cfg'
        if ((Test-Path $py) -and (Test-Path $cfg)) {
            $mark = ' '
            if ($name -eq $active) { $mark = '*' }
            Write-Host "  $mark $name"
        }
    }
    Write-Host "  (run 'venvnew <name> [python]' to create, 'venvswitch <name>' to switch)"
}

function deactivate {
    if ($script:_PC_ORIG_PATH) {
        $env:PATH = $script:_PC_ORIG_PATH
    } else {
        # Fallback: strip our prefixes.
        $env:PATH = ($env:PATH -split ';' | Where-Object {
            $_ -notlike "$PC_TOOLS*"
        }) -join ';'
    }
    # Restore (or remove) each variable we touched, using the snapshot taken
    # at activation time — so a pre-existing JAVA_HOME is put back, not deleted.
    foreach ($n in 'JAVA_HOME','DOTNET_ROOT','DOTNET_CLI_TELEMETRY_OPTOUT','NPM_CONFIG_PREFIX','VIRTUAL_ENV','UV_PYTHON_INSTALL_DIR') {
        if ($script:_PC_ORIG_ENV -and $script:_PC_ORIG_ENV.ContainsKey($n)) {
            Set-Item -Path "Env:$n" -Value $script:_PC_ORIG_ENV[$n]
        } else {
            Remove-Item "Env:$n" -ErrorAction SilentlyContinue
        }
    }
    # Restore the prompt captured at activation time (venv prefix).
    if ($script:_PC_ORIG_PROMPT) {
        $Prompt = $script:_PC_ORIG_PROMPT
    }
    Remove-Item Variable:_PC_ORIG_PROMPT -Scope Script -ErrorAction SilentlyContinue
    Remove-Item Function:deactivate -ErrorAction SilentlyContinue
    Remove-Item Function:venvnew -ErrorAction SilentlyContinue
    Remove-Item Function:venvlist -ErrorAction SilentlyContinue
    Remove-Item Function:venvswitch -ErrorAction SilentlyContinue
    Remove-Item Function:Get-ActiveVenvName -ErrorAction SilentlyContinue
    Write-Host 'Portable toolchain deactivated.'
}

# --- Python venv prompt prefix (cosmetic; restored on deactivate) --------
# Prepend "(<venvname>) " to $Prompt so the active venv is visible at a glance.
# Only touches $Prompt if it is a non-empty string (leaves custom `prompt`
# functions and non-interactive sessions alone); deactivate restores it.
$pyCurrentPrompt = Join-Path $PC_TOOLS 'python\current'
if ((Test-Path $pyCurrentPrompt) -and ($Prompt -is [string]) -and ($Prompt.Length -gt 0)) {
    $script:_PC_ORIG_PROMPT = $Prompt
    $Prompt = '(' + (Get-ActiveVenvName) + ') ' + $Prompt
}

Write-Host "Portable toolchain activated from: $PC_TOOLS"
$dn = if (Test-Path $dotnetDir) { $dotnetDir } else { '<not installed>' }
$ja = if (Test-Path $jdkDir) { $jdkDir } else { '<not installed>' }
$no = (Get-Command node -ErrorAction SilentlyContinue).Source
$py = (Get-Command python -ErrorAction SilentlyContinue).Source
$venvName = Get-ActiveVenvName
Write-Host "  dotnet : $dn"
Write-Host "  JAVA   : $ja"
Write-Host "  node   : $(if ($no) { $no } else { '<not installed>' })"
Write-Host "  python : $(if ($py) { $py } else { '<not installed>' })  [venv: $venvName]"
