@echo off
rem claude-profile for cmd.exe and PowerShell: runs claude-profile.ps1 with Windows PowerShell.
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0claude-profile.ps1" %*
exit /b %ERRORLEVEL%
