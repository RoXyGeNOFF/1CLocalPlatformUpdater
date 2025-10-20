@echo off
rem Запуск GUI-утилиты обновления платформы 1С
setlocal

set "PWSH=%ProgramFiles%\PowerShell\7\pwsh.exe"
if exist "%PWSH%" (
  "%PWSH%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0UpdaterGUI.ps1"
)
if not exist "%PWSH%" (
  powershell -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0UpdaterGUI.ps1"
)

if errorlevel 1 (
  echo Возникла ошибка при запуске GUI. См. лог: %LOCALAPPDATA%\1CPlatformUpdater\update.log
  pause
)

endlocal