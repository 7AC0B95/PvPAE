@echo off
setlocal
set "SCRIPT=%~dp0PVPAE-Updater.ps1"

if not exist "%LOCALAPPDATA%\PVPAE-Updater\config.json" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -FirstRun
) else (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%SCRIPT%" -LaunchTray
)
endlocal
