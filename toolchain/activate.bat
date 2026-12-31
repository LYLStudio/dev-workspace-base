@echo off
rem activate.bat — Load the portable toolchain into the CURRENT cmd.exe session.
rem
rem Usage:   toolchain\activate.bat
rem
rem This is a thin wrapper: it runs activate.ps1 in a child PowerShell,
rem captures the resulting environment (PATH, JAVA_HOME, DOTNET_ROOT, ...),
rem and re-applies it to this cmd.exe session via setlocal EnableDelayedExpansion.
rem
rem For PowerShell users, prefer dot-sourcing activate.ps1 directly:
rem   . .\toolchain\activate.ps1
rem
rem One-time install for a new machine:
rem   powershell -ExecutionPolicy Bypass -File toolchain\setup.ps1

setlocal EnableDelayedExpansion

set "SCRIPT_DIR=%~dp0"
set "ACTIVATE_PS1=%SCRIPT_DIR%activate.ps1"

if not exist "%ACTIVATE_PS1%" (
    echo [toolchain] activate.ps1 not found next to activate.bat
    exit /b 1
)

rem Temp file that receives the KEY=VALUE lines from the child PowerShell.
set "ENVFILE=%TEMP%\devtoolchain-env-%RANDOM%.txt"

rem Run activate.ps1 in a child PowerShell, then dump ONLY the variables we
rem manage (one KEY=VALUE per line) into the temp file. The child's stdout
rem (the activation banner) is discarded — we never parse it.
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
    ". '%ACTIVATE_PS1%' *> $null; ^
     $names = 'PATH','JAVA_HOME','DOTNET_ROOT','DOTNET_CLI_TELEMETRY_OPTOUT','NPM_CONFIG_PREFIX','VIRTUAL_ENV','UV_PYTHON_INSTALL_DIR'; ^
     $lines = foreach ($n in $names) { if (Test-Path \"Env:$n\") { \"$n=\" + (Get-Item \"Env:$n\").Value } }; ^
     Set-Content -Path '$ENVFILE' -Value $lines -Encoding UTF8"

if not exist "%ENVFILE%" (
    echo [toolchain] failed to capture environment from activate.ps1
    exit /b 1
)

rem Re-apply each KEY=VALUE line to this cmd.exe session.
rem (Values may contain '=' — split on the FIRST '=' only.)
for /f "usebackq tokens=1,* delims==" %%K in ("%ENVFILE%") do (
    set "VAL=%%L"
    set "%%K=!VAL!"
)

del "%ENVFILE%" >nul 2>&1

echo Portable toolchain activated (cmd.exe).
echo   Note: venv helpers (venvnew/venvlist/venvswitch) are PowerShell-only.
endlocal & (
    for %%K in (PATH JAVA_HOME DOTNET_ROOT DOTNET_CLI_TELEMETRY_OPTOUT NPM_CONFIG_PREFIX VIRTUAL_ENV UV_PYTHON_INSTALL_DIR) do set "%%K=!%%K!"
)
