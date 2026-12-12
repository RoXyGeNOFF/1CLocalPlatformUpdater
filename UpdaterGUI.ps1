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

. (Join-Path $PSScriptRoot 'Platform.ps1')

# Настройки и пути
$AppName = '1C Platform Updater'
$AppLogDir = Join-Path $env:LOCALAPPDATA '1CPlatformUpdater'
If (-not (Test-Path $AppLogDir)) { New-Item -Path $AppLogDir -ItemType Directory | Out-Null }
$LogFile = Join-Path $AppLogDir 'update.log'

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
$desc.Text = 'Installs the selected 1C platform version and removes the others. You will see the list before anything is removed.'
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

        $plan = Get-UpdatePlan -Package (Find-PlatformMsi -Folder $folder) -Installed @(Get-Installed1CPlatforms)

        if ($plan.AlreadyInstalled -and -not $plan.Remove) {
            [void][System.Windows.Forms.MessageBox]::Show("Version $($plan.Package.Version) is already installed, nothing to do.")
            return
        }

        # The list is shown before anything is removed
        $lines = @()
        if (-not $plan.AlreadyInstalled) { $lines += "Install: $($plan.Package.Version)"; $lines += '' }
        $lines += 'Remove:'
        if ($plan.Remove) { $plan.Remove | ForEach-Object { $lines += "  $($_.DisplayName) $($_.DisplayVersion)" } } else { $lines += '  nothing' }
        $lines += ''; $lines += 'Running 1C clients will be closed. Continue?'
        $answer = [System.Windows.Forms.MessageBox]::Show(($lines -join [Environment]::NewLine), $AppName, 'OKCancel', 'Warning')
        if ($answer -ne [System.Windows.Forms.DialogResult]::OK) { Write-Log 'Cancelled by user.'; return }

        $result = Invoke-UpdatePlan -Plan $plan -LogDir $AppLogDir
        Write-Log $result.Message
        $icon = if ($result.Ok) { 'Information' } else { 'Error' }
        [void][System.Windows.Forms.MessageBox]::Show($result.Message, $AppName, 'OK', $icon)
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


