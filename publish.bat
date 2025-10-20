@echo off
setlocal
set OUT=dist\UpdaterGUI.exe

where pwsh >nul 2>nul
if %errorlevel%==0 (
  pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0build.ps1" -Output "%~dp0%OUT%"
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0build.ps1" -Output "%~dp0%OUT%"
)

if exist "%~dp0%OUT%" (
  echo Built: %OUT%
) else (
  echo Build failed.
)

pause
endlocal

