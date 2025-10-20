param(
    [string]$Output = 'dist/UpdaterGUI.exe'
)

$ErrorActionPreference = 'Stop'

Write-Host 'Ensuring PS2EXE is available...'
if (-not (Get-Module -ListAvailable -Name ps2exe)) {
    Install-Module ps2exe -Scope CurrentUser -Force -AllowClobber -Repository PSGallery
}
Import-Module ps2exe -Force

New-Item -ItemType Directory -Force -Path (Split-Path $Output) | Out-Null

$src = Join-Path $PSScriptRoot 'UpdaterGUI.ps1'
$ico = Join-Path $PSScriptRoot 'assets/app.ico'
if (-not (Test-Path $ico)) { $ico = $null }

Write-Host "Building EXE -> $Output"
if ($ico) {
  Invoke-ps2exe -inputFile $src -outputFile $Output -noConsole -sta -requireAdmin -title '1C Platform Updater — By RoXyGeNOFF' -description 'By RoXyGeNOFF / https://DenisNekrasov.dev' -product '1C Platform Updater' -company 'RoXyGeNOFF' -iconFile $ico
} else {
  Write-Host 'Icon not found at assets/app.ico. Building without custom icon.'
  Invoke-ps2exe -inputFile $src -outputFile $Output -noConsole -sta -requireAdmin -title '1C Platform Updater — By RoXyGeNOFF' -description 'By RoXyGeNOFF / https://DenisNekrasov.dev' -product '1C Platform Updater' -company 'RoXyGeNOFF'
}

Write-Host 'Done.'

