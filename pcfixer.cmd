@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "PCFIXER_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "PCFIXER_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PCFIXER_PS%" (
    >&2 echo PCFixer requires Windows PowerShell 5.1.
    exit /b 1
)
"%PCFIXER_PS%" -NoLogo -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0PCFixer.ps1" %*
exit /b %ERRORLEVEL%
