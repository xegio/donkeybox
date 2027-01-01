# Pester 5 tests for Export-LaptopDrivers in windows/donkeybox.ps1 (gap list items 8 and 10): the laptop's own
# third-party drivers (Wi-Fi, Radeon, fingerprint, audio...) exported from its factory Windows for the Windows VM.
# Lifted out by its syntax tree; Get-CimInstance and pnputil are stand-ins.
BeforeAll {
    $src = Get-Content -Raw (Join-Path $PSScriptRoot '..\donkeybox.ps1')
    $ast = [Management.Automation.Language.Parser]::ParseInput($src, [ref]$null, [ref]$null)
    $fn = $ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Export-LaptopDrivers' }, $true)[0]
    . ([scriptblock]::Create($fn.Extent.Text))
    function Say($m, $c) { $script:Said += "$m`n" }
    function Set-Panel { }
    function Human($b) { "$b B" }
    function Get-CimInstance { param($ClassName, $ErrorAction) $script:Drivers }
    function pnputil.exe { $script:Exported += , @($args); New-Item -ItemType Directory -Force $args[2] | Out-Null; Set-Content (Join-Path $args[2] $args[1]) 'x' }
}
Describe 'Export-LaptopDrivers' {
    BeforeEach {
        $script:P2 = Join-Path ([IO.Path]::GetTempPath()) ("dbx-p2-" + [guid]::NewGuid()); New-Item -ItemType Directory $script:P2 | Out-Null
        $script:Exported = @(); $script:Said = ''; $NoDrivers = $false
    }
    AfterEach { Remove-Item $script:P2 -Recurse -Force -ErrorAction SilentlyContinue }
    It 'exports the third-party drivers of the hardware classes the VM gets, once each' {
        $script:Drivers = @(
            [pscustomobject]@{ InfName = 'oem12.inf'; DeviceClass = 'NET' },        # MediaTek Wi-Fi
            [pscustomobject]@{ InfName = 'oem12.inf'; DeviceClass = 'NET' },
            [pscustomobject]@{ InfName = 'oem30.inf'; DeviceClass = 'Display' },    # Radeon
            [pscustomobject]@{ InfName = 'oem7.inf'; DeviceClass = 'Biometric' },   # fingerprint
            [pscustomobject]@{ InfName = 'oem3.inf'; DeviceClass = 'PRINTER' },     # not the VM's business
            [pscustomobject]@{ InfName = 'netrtwlane.inf'; DeviceClass = 'NET' })   # in-box: Windows has it already
        Export-LaptopDrivers $script:P2
        ($script:Exported | ForEach-Object { $_[1] }) | Sort-Object | Should -Be @('oem12.inf', 'oem30.inf', 'oem7.inf')
        $script:Exported[0][0] | Should -Be '/export-driver'
        Test-Path (Join-Path $script:P2 'private/windows-drivers/oem12/oem12.inf') | Should -BeTrue
    }
    It 'says so and exports nothing when there are none (not the factory Windows)' {
        $script:Drivers = @()
        Export-LaptopDrivers $script:P2
        $script:Exported.Count | Should -Be 0
        $script:Said | Should -Match 'Windows Update'
    }
    It '-NoDrivers skips it' {
        $NoDrivers = $true; $script:Drivers = @([pscustomobject]@{ InfName = 'oem1.inf'; DeviceClass = 'NET' })
        Export-LaptopDrivers $script:P2
        $script:Exported.Count | Should -Be 0
    }
}
