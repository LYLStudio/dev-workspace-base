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

rem Run activate.ps1 in a child PowerShell and dump the resulting environment.
rem We use a marker line to separate the script's stdout from the env dump.
for /f "usebackq delims=" %%L in (`powershell -NoProfile -ExecutionPolicy Bypass -Command ^
    ". '%ACTIVATE_PS1%' *> $null; ^
     Write-Output '---ENV---'; ^
     Get-ChildItem Env: | ForEach-Object { \"$($_.Name)=$($_.Value)\" }"`) do (
    set "LINE=%%L"
    if "!LINE!"=="---ENV---" (
        set "IN_ENV=1"
    ) else (
        if defined IN_ENV (
            rem Only re-apply the variables we care about (avoid clobbering
            rem cmd.exe internals like =C:: or ProgramFiles(x86)).
            echo !LINE! | findstr /b /r "^[A-Za-z_][A-Za-z0-9_]*=" >nul
            if not errorlevel 1 (
                for /f "tokens=1,* delims==" %%K in ("!LINE!") do (
                    set "KEY=%%K"
                    set "VAL=%%L"
                    rem Strip the key= prefix from the value.
                    set "VAL=!VAL:%%K=!"
                    set "!KEY!=!VAL!"
                )
            )
        )
    )
)

if not defined PATH (
    echo [toolchain] failed to capture environment from activate.ps1
    exit /b 1
)

echo Portable toolchain activated (cmd.exe). Run 'deactivate' to leave.
endlocal & (
    for %%K in (PATH JAVA_HOME DOTNET_ROOT DOTNET_CLI_TELEMETRY_OPTOUT NPM_CONFIG_PREFIX VIRTUAL_ENV UV_PYTHON_INSTALL_DIR) do set "%%K=!%%K!"
)
