# Pester 5 tests for Get-StickDefault in windows/donkeybox.ps1 (review M3): the stick maker's default disk.
# The function is lifted out of the script by its syntax tree, so nothing else in donkeybox.ps1 runs.
#   Invoke-Pester .\windows\tests\stick-default.Tests.ps1 -Output Detailed

BeforeAll {
    $src = Get-Content -Raw (Join-Path $PSScriptRoot '..\donkeybox.ps1')
    $ast = [Management.Automation.Language.Parser]::ParseInput($src, [ref]$null, [ref]$null)
    $fn = $ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Get-StickDefault' }, $true)[0]
    . ([scriptblock]::Create($fn.Extent.Text))
    function Get-Partition { [CmdletBinding()] param($DiskNumber) [pscustomobject]@{ D = $DiskNumber } }
    function Get-Volume { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$p) process { [pscustomobject]@{ FileSystemLabel = $script:Labels[$p.D] } } }
    function Disk($n) { [pscustomobject]@{ Number = $n } }
}

Describe 'Get-StickDefault' {
    It 'picks the USB disk that already is a DonkeyBox stick' {
        $script:Labels = @{ 1 = 'BACKUP'; 2 = 'DONKEYBOX' }
        Get-StickDefault @((Disk 1), (Disk 2)) | Should -Be 2
    }
    It 'gives no default with two USB disks and no DonkeyBox stick (a backup drive is a USB disk too)' {
        $script:Labels = @{ 1 = 'BACKUP'; 2 = 'PHOTOS' }
        Get-StickDefault @((Disk 1), (Disk 2)) | Should -BeNullOrEmpty
    }
    It 'takes the only USB disk there is' {
        $script:Labels = @{ 3 = '' }
        Get-StickDefault @((Disk 3)) | Should -Be 3
    }
}
