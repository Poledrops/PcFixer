@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "PCFIXER_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "PCFIXER_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PCFIXER_PS%" (
    >&2 echo PCFixer requires Windows PowerShell 5.1.
    exit /b 1
)

rem Yonetici olarak yeniden baslatma. Atlamak icin: set PCFIXER_NO_ELEVATE=1
rem Verify standart oturum ister, bu yuzden yukseltilmez.
if "%PCFIXER_NO_ELEVATE%"=="1" goto run
if /i "%~1"=="-Action" if /i "%~2"=="Gaming" goto run
if /i "%~1"=="-Action" if /i "%~2"=="DisplayRefresh" goto run
if /i "%~1"=="-Action" if /i "%~2"=="QuickCheck" goto run
if /i "%~1"=="-Action" if /i "%~2"=="IncidentTimeline" goto run
if /i "%~1"=="-Action" if /i "%~2"=="Troubleshoot" goto run
if /i "%~1"=="-Action" if /i "%~2"=="History" goto run
if /i "%~1"=="-Action" if /i "%~2"=="GameBenchmark" goto run
if /i "%~1"=="-Action" if /i "%~2"=="Compare" goto run
echo %* | findstr /i /r /c:"-Action[ :=]*Verify" >nul && goto run
"%SystemRoot%\System32\fltmc.exe" >nul 2>&1 && goto run

if /i "%~1"=="--elevated" (
    >&2 echo Yonetici yetkisi alinamadi.
    exit /b 1
)
set "PCFIXER_SELF=%~f0"
set "PCFIXER_FWD=%*"
"%PCFIXER_PS%" -NoLogo -NoProfile -Command "try { Start-Process -FilePath $env:ComSpec -ArgumentList ('/k', ('\"\"' + $env:PCFIXER_SELF + '\" --elevated\"')) -Verb RunAs -ErrorAction Stop } catch { exit 1 }" 2>nul
if errorlevel 1 (
    >&2 echo Yonetici izni verilmedi. Standart oturumda devam etmek icin: set PCFIXER_NO_ELEVATE=1
    exit /b 1
)
exit /b 0

:run
if /i "%~1"=="--elevated" (
    "%PCFIXER_PS%" -NoLogo -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0PCFixer.ps1" %PCFIXER_FWD%
    exit /b %ERRORLEVEL%
)
"%PCFIXER_PS%" -NoLogo -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0PCFixer.ps1" %*
exit /b %ERRORLEVEL%
