BeforeAll {
    . "$PSScriptRoot/../Platform.ps1"
    $script:cyr = "1$([char]0x421):$(-join [char[]](0x41F,0x440,0x435,0x434,0x43F,0x440,0x438,0x44F,0x442,0x438,0x435)) 8"
    function New-Entry($Name, $Version, $Extra = @{}) {
        [pscustomobject](@{ DisplayName = $Name; DisplayVersion = $Version; PSChildName = "{$([guid]::NewGuid())}"; UninstallString = '' } + $Extra)
    }
    function New-Platform($Version) { [pscustomobject]@{ DisplayName = '1C'; DisplayVersion = $Version; ProductCode = "{$Version}" } }
    $script:package = [pscustomobject]@{ Folder = 'C:\d'; Path = 'C:\d\p.msi'; Version = '8.3.27.1000' }
}

Describe 'Platform detection' {
    It 'finds the platform in Latin and Cyrillic spelling' {
        Test-Is1CPlatform '1C:Enterprise 8 (x86-64) (8.3.24.1342)' '8.3.24.1342' | Should -BeTrue
        Test-Is1CPlatform '1C:Enterprise 8 Thin client (8.3.24.1342)' '8.3.24.1342' | Should -BeTrue
        Test-Is1CPlatform "$cyr (8.3.24.1342)" '8.3.24.1342' | Should -BeTrue
    }

    # Regression: the first version matched "1c" anywhere, including InstallSource
    # and Publisher, and uninstalled whatever it found.
    It 'never touches other software' {
        Mock Get-UninstallEntries {
            New-Entry 'Microsoft Visual C++ 2022' '14.38.33135' @{ InstallSource = 'C:\ProgramData\Package Cache\{F1C0A6E2-1111-4000-8000-000000000000}\' }
            New-Entry 'Some ERP client' '8.3.1.1' @{ Publisher = '1C-Rarus' }
            New-Entry '1C:EDT 2024.1' '2024.1.0.100'
            New-Entry '1C:Enterprise 80 tools' '8.0.0.1'
            New-Entry '1C:Enterprise 8 (8.3.24.1342)' '8.3.24.1342'
        }
        @(Get-Installed1CPlatforms).DisplayVersion | Should -Be '8.3.24.1342'
    }
}

Describe 'Update plan' {
    It 'removes other versions and keeps the target one' {
        $plan = Get-UpdatePlan -Package $package -Installed (New-Platform '8.3.24.1'), (New-Platform '8.3.27.1000')
        $plan.AlreadyInstalled | Should -BeTrue
        $plan.Remove.DisplayVersion | Should -Be '8.3.24.1'
    }
    It 'works on a clean machine' {
        $plan = Get-UpdatePlan -Package $package -Installed @()
        $plan.AlreadyInstalled | Should -BeFalse
        $plan.Remove.Count | Should -Be 0
    }
}

Describe 'Running the plan' {
    BeforeEach {
        Mock Stop-1CClients {}
        $script:calls = [System.Collections.Generic.List[string]]::new()
        $script:plan = Get-UpdatePlan -Package $package -Installed @(New-Platform '8.3.24.1')
    }
    It 'installs before removing' {
        Mock Invoke-Msi { $calls.Add($Arguments.Substring(0, 2)); 0 }
        (Invoke-UpdatePlan -Plan $plan -LogDir 'C:\l').Ok | Should -BeTrue
        $calls | Should -Be '/i', '/x'
    }
    It 'removes nothing when the install fails' {
        Mock Invoke-Msi { $calls.Add($Arguments.Substring(0, 2)); 1603 }
        $result = Invoke-UpdatePlan -Plan $plan -LogDir 'C:\l'
        $result.Ok | Should -BeFalse
        $result.Message | Should -Match '1603'
        $calls | Should -Be '/i'
    }
    It 'treats 3010 as success with a reboot' {
        Mock Invoke-Msi { 3010 }
        $result = Invoke-UpdatePlan -Plan $plan -LogDir 'C:\l'
        $result.Ok | Should -BeTrue
        $result.Message | Should -Match 'Restart'
    }
}
