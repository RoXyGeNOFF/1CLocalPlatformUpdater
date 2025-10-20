## 1C Platform Updater (EXE)

Удаляет с ПК все установленные платформы и устанавливает ту что указали по ссылке.
Для администрирования локальных баз 1С
Можете скачать исходники либо готовый exe в дирректории dist

Build a Windows .exe from the PowerShell GUI script.

### Prerequisites
- Windows
- Internet to install `ps2exe` from PSGallery on first build

### Build (one click)
1. Double-click `publish.bat`
2. Result: `dist/UpdaterGUI.exe`

### Build (manual)
```powershell
Set-ExecutionPolicy Bypass -Scope Process -Force
./build.ps1 -Output dist/UpdaterGUI.exe
```

### Run
- Double-click `dist/UpdaterGUI.exe` (runs as admin and STA, no console)

### What the app does
- Lets user select a 1C platform distribution folder
- Detects target version from MSI
- If same version already installed: shows a message and exits
- Stops 1C processes/services, uninstalls other 1C platform versions, installs the selected version
- Logs to `%LOCALAPPDATA%/1CPlatformUpdater/`

### Notes
- Uninstall and install are logged via MSI verbose logs.
- On very old PowerShell, prefer EXE mode to avoid encoding issues.



