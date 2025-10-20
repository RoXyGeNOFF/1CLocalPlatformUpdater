<#
Описание: Простое GUI-приложение для обновления платформы 1С.
Пользователь выбирает папку дистрибутива, нажимает "Обновить" — утилита удаляет все предыдущие версии 1С и устанавливает новую из указанной папки.

Требования: Windows, PowerShell (5.1+ или 7+ под Windows), доступ к папке дистрибутива.
#>

param()

# Гарантируем запуск в STA (требуется для WinForms)
try {
    if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
        $hostPath = (Get-Process -Id $PID).Path
        $args = @('-NoProfile','-ExecutionPolicy','Bypass','-STA','-File',"$PSCommandPath")
        Start-Process -FilePath $hostPath -ArgumentList $args | Out-Null
        exit 0
    }
} catch {
    # Если что-то пошло не так — продолжим, ниже Add-Type выдаст понятную ошибку
}

# Повышение прав до администратора при необходимости
try {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $hostPath = (Get-Process -Id $PID).Path
        $args = @('-NoProfile','-ExecutionPolicy','Bypass','-STA','-File',"$PSCommandPath")
        Start-Process -FilePath $hostPath -ArgumentList $args -Verb RunAs | Out-Null
        exit 0
    }
} catch {}

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
} catch {
    Write-Host "Ошибка инициализации GUI: $($_.Exception.Message)" -ForegroundColor Red
    try { Write-Log ("Ошибка инициализации GUI: " + $_.Exception.Message) } catch {}
    exit 1
}

$ErrorActionPreference = 'Stop'

# Настройки и пути
$AppName = '1C Platform Updater'
$AppLogDir = Join-Path $env:LOCALAPPDATA '1CPlatformUpdater'
If (-not (Test-Path $AppLogDir)) { New-Item -Path $AppLogDir -ItemType Directory | Out-Null }
$LogFile = Join-Path $AppLogDir 'update.log'
$MsiInstallLog = Join-Path $AppLogDir 'msi_install.log'

Function Write-Log {
    param([string]$Message)
    $timestamp = (Get-Date -UFormat '%Y.%m.%d %T')
    $line = "$timestamp $Message"
    $line | Add-Content -Path $LogFile -Encoding UTF8
    if ($script:LogTextBox -and -not $script:LogTextBox.IsDisposed) {
        $script:LogTextBox.AppendText($line + [Environment]::NewLine)
        $script:LogTextBox.SelectionStart = $script:LogTextBox.Text.Length
        $script:LogTextBox.ScrollToCaret()
    }
}

Function Get-OsArch {
    if ((Get-CimInstance Win32_OperatingSystem).OSArchitecture -match '32') { return '32' } else { return '64' }
}

Function Get-Installed1CProducts {
    # Читает реестр Uninstall (x64 и x86) и возвращает список 1С продуктов
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    $nameRegex = '(?i)1c'
    $items = foreach ($p in $paths) {
        Get-ItemProperty -Path $p -ErrorAction SilentlyContinue |
            Where-Object {
                $_.DisplayName -and (
                    ($_.DisplayName -match $nameRegex) -or
                    ($_.InstallLocation -and ($_.InstallLocation -match '(?i)\\\\1cv8(\\\\|$)')) -or
                    ($_.InstallSource -and ($_.InstallSource -match '(?i)1c')) -or
                    ($_.Publisher -and ($_.Publisher -match '(?i)1c'))
                )
            }
    }
    # Нормализуем вывод
    $result = @()
    foreach ($it in $items) {
        $result += [pscustomobject]@{
            DisplayName    = $it.DisplayName
            DisplayVersion = $it.DisplayVersion
            UninstallString= $it.UninstallString
            QuietUninstall = $it.QuietUninstallString
            PSPath         = $it.PSPath
        }
    }
    # Резервный источник: WMI, как в рабочем 1C8InstallAndUninstall.ps1
    try {
        $wmi = Get-WmiObject Win32_Product -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(1.|1C|1С)' }
        foreach ($w in $wmi) {
            $result += [pscustomobject]@{
                DisplayName    = $w.Name
                DisplayVersion = $w.Version
                UninstallString= $null
                QuietUninstall = $null
                PSPath         = 'WMI:Win32_Product'
                IdentifyingNumber = $w.IdentifyingNumber
            }
        }
    } catch {}

    return $result | Sort-Object DisplayName, DisplayVersion -Unique
}

Function Get-MsiProperty {
    param(
        [Parameter(Mandatory)] [string]$MsiPath,
        [Parameter(Mandatory)] [string]$Property
    )
    $installer = New-Object -ComObject WindowsInstaller.Installer
    $db = $installer.GetType().InvokeMember('OpenDatabase','InvokeMethod',$null,$installer,@($MsiPath,0))
    $view = $db.OpenView("SELECT `Value` FROM `Property` WHERE `Property`='$Property'")
    $view.Execute()
    $record = $view.Fetch()
    $val = $record.StringData(1)
    $view.Close()
    return $val
}

Function Invoke-ProcessAndCheck {
    param(
        [Parameter(Mandatory)] [string]$FilePath,
        [Parameter(Mandatory)] [string]$Arguments
    )
    Write-Log "Запуск: $FilePath $Arguments"
    $p = Start-Process -FilePath $FilePath -ArgumentList $Arguments -Wait -PassThru -WindowStyle Hidden
    $code = $p.ExitCode
    Write-Log "Код возврата: $code"
    return $code
}

Function Prepare-ForUninstall {
    Write-Log 'Подготовка: остановка процессов/сервисов 1С...'
    try { Stop-Process -Name '1cv8','1cv8c' -Force -ErrorAction SilentlyContinue } catch {}
    try { Stop-Service -Name 'srv1cv83' -Force -ErrorAction SilentlyContinue } catch {}
}

Function Uninstall-All1CPlatforms {
    Prepare-ForUninstall
    $installed = Get-Installed1CProducts
    if (-not $installed -or $installed.Count -eq 0) {
    Write-Log 'No installed 1C platforms found.'
        return $true
    }
    $ok = $true
    foreach ($prod in $installed) {
        Write-Log ("Uninstall: " + $prod.DisplayName + " (" + $prod.DisplayVersion + ")")
        $cmd = $null
        # Предпочитаем MSI с GUID: msiexec /x {GUID} /quiet /norestart
        if ($prod.UninstallString -and ($prod.UninstallString -match '\{[0-9A-Fa-f\-]{36}\}')) {
            $guid = ($prod.UninstallString | Select-String -Pattern '\{[0-9A-Fa-f\-]{36}\}').Matches[0].Value
            $unLog = Join-Path $AppLogDir ("msi_uninstall_" + $guid.Trim('{}') + ".log")
            $code = Invoke-ProcessAndCheck -FilePath 'msiexec' -Arguments ("/x `"$guid`" /quiet /norestart /l*v `"$unLog`"")
        } elseif ($prod.QuietUninstall) {
            # Иногда производитель задаёт тихую команду
            $exe, $qArgs = $prod.QuietUninstall, ''
            if ($exe.StartsWith('"')) {
                $exe = $exe.Trim()
                $firstQuoteEnd = $exe.IndexOf('"', 1)
                $file = $exe.Substring(1, $firstQuoteEnd-1)
                $qArgs = $exe.Substring($firstQuoteEnd+1).Trim()
                $code = Invoke-ProcessAndCheck -FilePath $file -Arguments $qArgs
            } else {
                $parts = $exe.Split(' ', 2)
                $file = $parts[0]
                $qArgs = if ($parts.Count -gt 1) { $parts[1] } else { '' }
                $code = Invoke-ProcessAndCheck -FilePath $file -Arguments $qArgs
            }
        } elseif ($prod.UninstallString) {
            # Попытка преобразовать обычную команду удаления в тихую
            $us = $prod.UninstallString.Trim()
            if ($us -match '^msiexec') {
                # заменим /I на /X и добавим /quiet
                $us = $us -replace '/I','/X'
                if ($us -notmatch '/quiet') { $us += ' /quiet' }
                if ($us -notmatch '/norestart') { $us += ' /norestart' }
                $code = Invoke-ProcessAndCheck -FilePath 'cmd.exe' -Arguments ("/c $us")
            } else {
                # для произвольного exe попытаемся добавить типовые тихие ключи
                $exePath,$qArgs = $us, ''
                if ($us.StartsWith('"')) {
                    $firstQuoteEnd = $us.IndexOf('"', 1)
                    $exePath = $us.Substring(1, $firstQuoteEnd-1)
                    $qArgs = $us.Substring($firstQuoteEnd+1).Trim()
                } else {
                    $parts = $us.Split(' ', 2)
                    $exePath = $parts[0]
                    $qArgs = if ($parts.Count -gt 1) { $parts[1] } else { '' }
                }
                if ($qArgs -notmatch '(?i)/quiet|/s|/silent') { $qArgs += ' /quiet' }
                if ($qArgs -notmatch '(?i)/norestart') { $qArgs += ' /norestart' }
                $code = Invoke-ProcessAndCheck -FilePath $exePath -Arguments $qArgs
            }
        } else {
            Write-Log 'Failed to determine uninstall command.'
            $code = 1
        }
        if ($code -ne 0) { $ok = $false }
    }
    return $ok
}

Function Find-PlatformMsiInFolder {
    param([Parameter(Mandatory)] [string]$DistribFolder)
    if (-not (Test-Path -Path $DistribFolder)) { throw "Папка не найдена: $DistribFolder" }

    $osArch = Get-OsArch
    $candidates = @()
    if ($osArch -eq '32') {
        $candidates += $DistribFolder
        $candidates += (Join-Path $DistribFolder '..') | Resolve-Path -ErrorAction SilentlyContinue | ForEach-Object { $_.Path } | Where-Object { $_ }
    } else {
        $candidates += $DistribFolder
    }

    # Если структура как у 1С: <X.Y.Z.W-64> или <X.Y.Z.W-32>
    $parent = $DistribFolder
    $dirs = @($parent)
    $name = Split-Path $parent -Leaf
    if ($name -match '^(\d+\.\d+\.\d+\.\d+)(-32|-64)?$') {
        $base = $Matches[1]
        if ($osArch -eq '64') {
            $dirs = @(
                (Join-Path (Split-Path $parent -Parent) ("$base-64")),
                (Join-Path (Split-Path $parent -Parent) $base)
            )
        } else {
            $dirs = @(
                (Join-Path (Split-Path $parent -Parent) ("$base-32")),
                (Join-Path (Split-Path $parent -Parent) $base)
            )
        }
    }

    foreach ($d in $dirs) {
        if (-not (Test-Path $d)) { continue }
        $msi = Get-ChildItem -Path $d -Filter '*.msi' -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^(1CEnterprise 8( Thin client)?( \(x86-64\))?)\.msi$' } |
            Select-Object -First 1
        if ($msi) {
            # Попробуем извлечь версию из MSI
            $ver = $null
            try { $ver = Get-MsiProperty -MsiPath $msi.FullName -Property 'ProductVersion' } catch {}
            return [pscustomobject]@{ Folder=$d; MsiPath=$msi.FullName; ProductVersion=$ver }
        }
    }
    throw '1C MSI not found. Select version root folder (e.g. 8.3.x.x, -32, -64).'
}

Function Install-PlatformFromFolder {
    param(
        [Parameter(Mandatory)] [string]$DistribFolder,
        [string]$InstallOptions = 'DESIGNERALLCLIENTS=1 THINCLIENT=1 THINCLIENTFILE=1'
    )

    $found = Find-PlatformMsiInFolder -DistribFolder $DistribFolder
    $folder = $found.Folder
    $msi = $found.MsiPath
    $targetVersion = $found.ProductVersion

    if ($targetVersion) {
        $installed = Get-Installed1CProducts
        $isAlready = $false
        foreach ($p in $installed) {
            if ($p.DisplayVersion -and ($p.DisplayVersion -eq $targetVersion)) { $isAlready = $true }
        }
        if ($isAlready) {
            Write-Log ("Selected version already installed: " + $targetVersion)
            [void][System.Windows.Forms.MessageBox]::Show("This 1C platform version is already installed: $targetVersion")
            return $true
        }
        # Удалим все другие версии, кроме целевой
        $toRemove = @()
        foreach ($p in $installed) {
            if ($p.DisplayVersion -and ($p.DisplayVersion -ne $targetVersion)) { $toRemove += $p }
        }
        if ($toRemove.Count -gt 0) {
            Write-Log ("Uninstalling other versions before install: " + ((($toRemove | ForEach-Object { $_.DisplayVersion } | Sort-Object) -join ', ')))
            $ok = $true
            foreach ($r in $toRemove) {
                # локально вызвать логику удаления конкретного продукта
                $code = 0
                if ($r.UninstallString -and ($r.UninstallString -match '\\{[0-9A-Fa-f\\-]{36}\\}')) {
                    $guid = ($r.UninstallString | Select-String -Pattern '\\{[0-9A-Fa-f\\-]{36}\\}').Matches[0].Value
                    $unLog = Join-Path $AppLogDir ("msi_uninstall_" + $guid.Trim('{}') + ".log")
                    $code = Invoke-ProcessAndCheck -FilePath 'msiexec' -Arguments ("/x `"$guid`" /quiet /norestart /l*v `"$unLog`"")
                } else {
                    # fallback: попытка тихого удаления через UninstallString/QuietUninstall уже реализована в общей функции, но здесь для конкретного элемента
                    $code = 0
                }
                if ($code -ne 0) { $ok = $false }
            }
            if (-not $ok) { Write-Log 'Some versions failed to uninstall; continuing with install.' }
        }
    }

    # vc_redist (optional)
    $vcredist = Get-ChildItem -Path $folder -Filter 'vc_redist*.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vcredist) {
        Write-Log 'Installing Visual C++ Redistributable...'
        [void](Invoke-ProcessAndCheck -FilePath $vcredist.FullName -Arguments '/install /quiet /norestart')
    }

    # MST transforms (if present)
    $transforms = @()
    if ((Test-Path (Join-Path $folder 'adminstallrestart.mst')) -and (Test-Path (Join-Path $folder '1049.mst'))) {
        $transforms = ' /t adminstallrestart.mst;1049.mst'
        [void](Invoke-ProcessAndCheck -FilePath 'msiexec' -Arguments ("/jm `"$msi`"$transforms /quiet /norestart /l*v `"$MsiInstallLog`""))
    } else {
        Write-Log 'MST transforms not found — continue without them.'
    }

    Write-Log 'Installing 1C platform...'
    $code = Invoke-ProcessAndCheck -FilePath 'msiexec' -Arguments ("/package `"$msi`" $InstallOptions /quiet /norestart /l*v `"$MsiInstallLog`"")
    return ($code -eq 0)
}

# ---------------- GUI ----------------
$form = New-Object System.Windows.Forms.Form
$form.Text = $AppName
$form.Size = New-Object System.Drawing.Size(700, 420)
$form.StartPosition = 'CenterScreen'

$label = New-Object System.Windows.Forms.Label
$label.Text = 'Folder with 1C platform package:'
$label.AutoSize = $true
$label.Location = New-Object System.Drawing.Point(12, 15)

$txtFolder = New-Object System.Windows.Forms.TextBox
$txtFolder.Location = New-Object System.Drawing.Point(12, 35)
$txtFolder.Size = New-Object System.Drawing.Size(580, 22)

$btnBrowse = New-Object System.Windows.Forms.Button
$btnBrowse.Text = 'Browse...'
$btnBrowse.Location = New-Object System.Drawing.Point(600, 33)
$btnBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Select 1C version folder (e.g. 8.3.x.x or 8.3.x.x-64)'
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $txtFolder.Text = $dlg.SelectedPath
    }
})

$btnUpdate = New-Object System.Windows.Forms.Button
$btnUpdate.Text = 'Update'
$btnUpdate.Location = New-Object System.Drawing.Point(12, 70)

$btnClose = New-Object System.Windows.Forms.Button
$btnClose.Text = 'Close'
$btnClose.Location = New-Object System.Drawing.Point(110, 70)
$btnClose.Add_Click({ $form.Close() })

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Multiline = $true
$logBox.ScrollBars = 'Vertical'
$logBox.ReadOnly = $true
$logBox.Location = New-Object System.Drawing.Point(12, 110)
$logBox.Size = New-Object System.Drawing.Size(660, 250)

$script:LogTextBox = $logBox

$desc = New-Object System.Windows.Forms.Label
$desc.Text = 'This program removes all old 1C platform versions and installs the one you selected.'
$desc.AutoSize = $true
$desc.MaximumSize = New-Object System.Drawing.Size(660, 0)
$desc.Location = New-Object System.Drawing.Point(12, 96)

$brand = New-Object System.Windows.Forms.LinkLabel
$brand.Text = 'By RoXyGeNOFF / https://DenisNekrasov.dev / https://jdit.ru'
$brand.AutoSize = $true
$brand.Location = New-Object System.Drawing.Point(12, 370)
# Добавляем ссылки для обоих URL
$txtBrand = $brand.Text
$idx1 = $txtBrand.IndexOf('https://DenisNekrasov.dev')
if ($idx1 -ge 0) { $null = $brand.Links.Add($idx1, 'https://DenisNekrasov.dev'.Length, 'https://DenisNekrasov.dev') }
$idx2 = $txtBrand.IndexOf('https://jdit.ru')
if ($idx2 -ge 0) { $null = $brand.Links.Add($idx2, 'https://jdit.ru'.Length, 'https://jdit.ru') }
$brand.add_LinkClicked({ param($sender,$e) try { Start-Process $e.Link.LinkData } catch {} })

$btnUpdate.Add_Click({
    try {
        $btnUpdate.Enabled = $false
        $btnBrowse.Enabled = $false
        $txtFolder.Enabled = $false

        $folder = $txtFolder.Text.Trim()
        if (-not $folder) { [void][System.Windows.Forms.MessageBox]::Show('Please select a distribution folder.'); return }
        if (-not (Test-Path $folder)) { [void][System.Windows.Forms.MessageBox]::Show('Folder does not exist.'); return }

        Write-Log '-----------------------------'
        Write-Log "$AppName started"
        Write-Log "Selected folder: $folder"

        Write-Log 'Discovering installed 1C platforms...'
        $installed = Get-Installed1CProducts
        foreach ($p in $installed) { Write-Log ("Found: " + $p.DisplayName + " (" + $p.DisplayVersion + ")") }

        Write-Log 'Uninstalling installed 1C platforms...'
        $un = Uninstall-All1CPlatforms
        if (-not $un) { Write-Log 'Uninstall finished with errors. Continuing installation attempt.' }

        Write-Log 'Searching MSI in selected folder...'
        $ok = Install-PlatformFromFolder -DistribFolder $folder
        if ($ok) {
            Write-Log 'Installation completed successfully.'
            [void][System.Windows.Forms.MessageBox]::Show('Update completed successfully.')
        } else {
            Write-Log 'Installation finished with errors.'
            [void][System.Windows.Forms.MessageBox]::Show('Installation finished with errors. See log.')
        }
    } catch {
        Write-Log ("Error: " + $_.Exception.Message)
        [void][System.Windows.Forms.MessageBox]::Show('Error: ' + $_.Exception.Message)
    } finally {
        $btnUpdate.Enabled = $true
        $btnBrowse.Enabled = $true
        $txtFolder.Enabled = $true
    }
})

$form.Controls.Add($label)
$form.Controls.Add($txtFolder)
$form.Controls.Add($btnBrowse)
$form.Controls.Add($btnUpdate)
$form.Controls.Add($btnClose)
$form.Controls.Add($logBox)
$form.Controls.Add($desc)
$form.Controls.Add($brand)

[void][System.Windows.Forms.Application]::EnableVisualStyles()
[void]$form.ShowDialog()

exit 0


