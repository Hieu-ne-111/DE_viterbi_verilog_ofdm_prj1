@echo off
setlocal
cd /d "%~dp0"
where py.exe >nul 2>&1
if errorlevel 1 (
    python.exe -u "Mo_OFDM.pyw"
) else (
    py.exe -3 -u "Mo_OFDM.pyw"
)
if errorlevel 1 pause
