# Platform detection, update plan and MSI calls. No GUI here, so it can be tested.

# Only the platform itself: "1C:Enterprise 8 (8.3.24.1342)", "1С:Предприятие 8 ...".
# The letter C is Latin or Cyrillic, \u0421. EDT, Executor, licensing and any third-party
# software must never match: everything that matches gets uninstalled.
$script:PlatformName = '^1[C\u0421]:(Enterprise|\u041F\u0440\u0435\u0434\u043F\u0440\u0438\u044F\u0442\u0438\u0435) 8(?=$|[ .(])'
$script:PlatformVersion = '^8\.\d+\.\d+\.\d+$'
$script:MsiName = '^1CEnterprise 8( Thin client)?( \(x86-64\))?\.msi$'
$script:GuidPattern = '\{[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\}'
# 0 - done, 3010 - done, reboot required, 1605 - already uninstalled
$script:MsiOk = 0, 3010

function Test-Is1CPlatform {
    param([string]$DisplayName, [string]$DisplayVersion)
    ($DisplayName -match $script:PlatformName) -and ($DisplayVersion -match $script:PlatformVersion)
}

function Get-UninstallEntries {
    Get-ItemProperty -ErrorAction SilentlyContinue -Path @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
}

# Win32_Product is deliberately not used: querying it makes Windows verify and
# repair every MSI package on the machine.
function Get-Installed1CPlatforms {
    foreach ($entry in Get-UninstallEntries) {
        if (-not (Test-Is1CPlatform $entry.DisplayName $entry.DisplayVersion)) { continue }
        $code = @($entry.PSChildName, $entry.UninstallString) -match $script:GuidPattern | Select-Object -First 1
        if (-not $code) { continue }
        [pscustomobject]@{
            DisplayName    = $entry.DisplayName
            DisplayVersion = $entry.DisplayVersion
            ProductCode    = [regex]::Match($code, $script:GuidPattern).Value
        }
    }
}

function Get-MsiProperty {
    param([Parameter(Mandatory)][string]$MsiPath, [Parameter(Mandatory)][string]$Property)
    $installer = New-Object -ComObject WindowsInstaller.Installer
    $invoke = { param($target, $name, $kind, $arguments) $target.GetType().InvokeMember($name, $kind, $null, $target, $arguments) }
    $db = & $invoke $installer 'OpenDatabase' 'InvokeMethod' @($MsiPath, 0)
    $view = & $invoke $db 'OpenView' 'InvokeMethod' @("SELECT ``Value`` FROM ``Property`` WHERE ``Property``='$Property'")
    [void](& $invoke $view 'Execute' 'InvokeMethod' $null)
    $record = & $invoke $view 'Fetch' 'InvokeMethod' $null
    if ($record) { & $invoke $record 'StringData' 'GetProperty' @(1) }
    [void](& $invoke $view 'Close' 'InvokeMethod' $null)
}

function Find-PlatformMsi {
    param([Parameter(Mandatory)][string]$Folder)
    $msi = @(Get-ChildItem -LiteralPath $Folder -Filter '*.msi' -File | Where-Object Name -Match $script:MsiName)
    if ($msi.Count -eq 0) { throw "No 1C platform MSI in $Folder. Select the unpacked distribution folder." }
    if ($msi.Count -gt 1) { throw "Several platform MSI files in ${Folder}: $($msi.Name -join ', '). Keep one." }
    $version = Get-MsiProperty -MsiPath $msi[0].FullName -Property 'ProductVersion'
    if ($version -notmatch $script:PlatformVersion) { throw "Unexpected version '$version' in $($msi[0].Name)." }
    [pscustomobject]@{ Folder = $Folder; Path = $msi[0].FullName; Version = $version }
}

function Get-UpdatePlan {
    param([Parameter(Mandatory)]$Package, [object[]]$Installed = @())
    [pscustomobject]@{
        Package          = $Package
        AlreadyInstalled = $Installed.DisplayVersion -contains $Package.Version
        Remove           = @($Installed | Where-Object { $_ -and $_.DisplayVersion -ne $Package.Version })
    }
}

function Invoke-Msi {
    param([Parameter(Mandatory)][string]$Arguments)
    (Start-Process -FilePath msiexec.exe -ArgumentList $Arguments -Wait -PassThru -WindowStyle Hidden).ExitCode
}

# The new version goes in first. 1C versions live side by side, so if the install
# fails the machine keeps a working platform.
function Invoke-UpdatePlan {
    param([Parameter(Mandatory)]$Plan, [Parameter(Mandatory)][string]$LogDir)
    $reboot = $false
    Stop-1CClients

    if (-not $Plan.AlreadyInstalled) {
        $transforms = ''
        $mst = 'adminstallrestart.mst', '1049.mst' | ForEach-Object { Join-Path $Plan.Package.Folder $_ }
        if (-not ($mst | Where-Object { -not (Test-Path -LiteralPath $_) })) { $transforms = " TRANSFORMS=`"$($mst -join ';')`"" }
        $log = Join-Path $LogDir 'msi_install.log'
        $code = Invoke-Msi "/i `"$($Plan.Package.Path)`"$transforms DESIGNERALLCLIENTS=1 THINCLIENT=1 THINCLIENTFILE=1 /quiet /norestart /l*v `"$log`""
        if ($code -notin $script:MsiOk) {
            return [pscustomobject]@{ Ok = $false; Message = "Install failed, msiexec code $code. Nothing was removed. Log: $log" }
        }
        $reboot = $code -eq 3010
    }

    $failed = @()
    foreach ($product in $Plan.Remove) {
        $log = Join-Path $LogDir "msi_uninstall_$($product.DisplayVersion).log"
        $code = Invoke-Msi "/x $($product.ProductCode) /quiet /norestart /l*v `"$log`""
        if ($code -eq 3010) { $reboot = $true }
        if ($code -notin ($script:MsiOk + 1605)) { $failed += "$($product.DisplayVersion) (code $code)" }
    }
    $message = "Version $($Plan.Package.Version) is installed."
    if ($failed) { $message += " Could not remove: $($failed -join ', ')." }
    if ($reboot) { $message += ' Restart Windows to finish.' }
    [pscustomobject]@{ Ok = -not $failed; Message = $message }
}

function Stop-1CClients {
    Get-Process -Name '1cv8', '1cv8c', '1cv8s' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}
