@echo off
setlocal
rem Yapay zeka tanisi yonetici yetkisi olmadan calisir.
set PCFIXER_NO_ELEVATE=1
call "%~dp0pcfixer.cmd" -Action AiDiagnosis
pause
