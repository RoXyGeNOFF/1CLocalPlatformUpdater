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

# PS2EXE packs a single file, so Platform.ps1 is inlined
$include = ". (Join-Path `$PSScriptRoot 'Platform.ps1')"
$gui = Get-Content -Raw -Encoding UTF8 (Join-Path $PSScriptRoot 'UpdaterGUI.ps1')
if (-not $gui.Contains($include)) { throw 'Platform.ps1 include line not found in UpdaterGUI.ps1' }
$src = Join-Path ([IO.Path]::GetTempPath()) 'UpdaterGUI.build.ps1'
$gui.Replace($include, (Get-Content -Raw -Encoding UTF8 (Join-Path $PSScriptRoot 'Platform.ps1'))) | Set-Content -Encoding UTF8 $src
$ico = Join-Path $PSScriptRoot 'assets/app.ico'
if (-not (Test-Path $ico)) { $ico = $null }

Write-Host "Building EXE -> $Output"
if ($ico) {
  Invoke-ps2exe -inputFile $src -outputFile $Output -noConsole -sta -requireAdmin -title '1C Platform Updater - By RoXyGeNOFF' -description 'By RoXyGeNOFF / https://DenisNekrasov.dev' -product '1C Platform Updater' -company 'RoXyGeNOFF' -iconFile $ico
} else {
  Write-Host 'Icon not found at assets/app.ico. Building without custom icon.'
  Invoke-ps2exe -inputFile $src -outputFile $Output -noConsole -sta -requireAdmin -title '1C Platform Updater - By RoXyGeNOFF' -description 'By RoXyGeNOFF / https://DenisNekrasov.dev' -product '1C Platform Updater' -company 'RoXyGeNOFF'
}

Write-Host 'Done.'

