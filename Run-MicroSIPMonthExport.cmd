@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Import-MicroSIPMonth.ps1" %*
set "exportExitCode=%ERRORLEVEL%"
echo.
pause
exit /b %exportExitCode%
