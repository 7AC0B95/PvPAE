@echo off
setlocal
set "SCRIPT=%~dp0PVPAE-Updater.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
if errorlevel 1 pause
endlocal
