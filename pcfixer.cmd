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
if /i "%~1"=="--elevated" goto check_elevation

rem Determine the route without changing the original arguments in %%*.
:scan_arguments
if "%~1"=="" goto empty_argument
for %%A in (Gaming DisplayRefresh QuickCheck IncidentTimeline Troubleshoot History GameBenchmark Compare Verify AiDiagnosis) do (
    if /i "%~1"=="-Action" if /i "%~2"=="%%A" goto run_original
    if /i "%~1"=="-Action:%%A" goto run_original
)
rem JSON output stays attached to the calling console so it can be redirected.
if /i "%~1"=="-Json" goto run_original
shift /1
goto scan_arguments

:empty_argument
if not "%1"=="" (
    shift /1
    goto scan_arguments
)

:check_elevation
"%SystemRoot%\System32\fltmc.exe" >nul 2>&1 && goto run
if /i "%~1"=="--elevated" (
    >&2 echo Yonetici yetkisi alinamadi.
    exit /b 1
)

:elevate
rem The elevated process does not inherit this environment, so the working
rem directory and the original arguments travel on its command line.
set "PCFIXER_SELF=%~f0"
set "PCFIXER_FWD=%*"
set "PCFIXER_CWD=%CD%"
"%PCFIXER_PS%" -NoLogo -NoProfile -Command "$q = [char]34; $line = 'pushd ' + $q + $env:PCFIXER_CWD + $q + ' && ' + $q + $env:PCFIXER_SELF + $q + ' --elevated ' + $env:PCFIXER_FWD; try { Start-Process -FilePath $env:ComSpec -ArgumentList ('/k ' + $line) -Verb RunAs -ErrorAction Stop } catch { exit 1 }" 2>nul
if errorlevel 1 (
    >&2 echo Yonetici izni verilmedi. Standart oturumda devam etmek icin: set PCFIXER_NO_ELEVATE=1
    exit /b 1
)
exit /b 0

:run
if /i not "%~1"=="--elevated" goto run_original
rem Drop the --elevated marker and forward the remaining arguments unchanged.
set "PCFIXER_FWD=%*"
call set "PCFIXER_FWD=%%PCFIXER_FWD:*--elevated=%%"
"%PCFIXER_PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0PCFixer.ps1" %PCFIXER_FWD%
exit /b %ERRORLEVEL%

:run_original
"%PCFIXER_PS%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0PCFixer.ps1" %*
exit /b %ERRORLEVEL%
