# Pester 5 tests for the Secure Boot practice-run pieces on Windows (Dec 31):
#  - donkeybox.ps1: Test-DbxTestConf / Assert-DbxRealStick, so a real stick never carries practice settings
#    (TEST_GUESTS=fake = busybox stand-ins instead of Windows and macOS);
#  - test-vm.ps1 -SecureBoot on|off: the VBoxManage calls, against a stub VBoxManage that only records them.
# The pieces are lifted out of the scripts by their syntax tree, so nothing else in them runs (no VirtualBox, no admin).
#   Invoke-Pester ./windows/tests/secureboot-options.Tests.ps1 -Output Detailed

BeforeAll {
    function Lift([string]$file, [scriptblock]$pick) {
        $src = Get-Content -Raw (Join-Path $PSScriptRoot "..\$file")
        $ast = [Management.Automation.Language.Parser]::ParseInput($src, [ref]$null, [ref]$null)
        $ast.FindAll($pick, $true)
    }
    foreach ($n in 'Test-DbxTestConf', 'Assert-DbxRealStick') {
        $fn = Lift 'donkeybox.ps1' { param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq $n }
        . ([scriptblock]::Create($fn[0].Extent.Text))
    }
    function Say($m, $c) { $script:Said += , $m }
    # test-vm.ps1's "if ($SecureBoot) { ... }" block, run as a script block of its own.
    $if = Lift 'test-vm.ps1' { param($a) $a -is [Management.Automation.Language.IfStatementAst] -and $a.Clauses[0].Item1.Extent.Text -eq '$SecureBoot' }
    $script:SecureBootBlock = $if[0].Extent.Text
}

Describe 'Real stick guard (donkeybox.ps1)' {
    BeforeEach {
        $script:Said = @()
        $script:Root = (Join-Path $TestDrive ([guid]::NewGuid())) + [IO.Path]::DirectorySeparatorChar
        New-Item -ItemType Directory -Force "${Root}donkeybox" | Out-Null
    }
    It 'passes a clean stick' {
        Set-Content "${Root}donkeybox.conf" "BOOT_PICKER=refind`nSB_MOK=auto"
        { Assert-DbxRealStick $Root } | Should -Not -Throw
    }
    It 'stops on stand-in guests (TEST_GUESTS=fake) in either conf' {
        Set-Content "${Root}donkeybox.conf" 'BOOT_PICKER=refind'
        Set-Content (Join-Path "${Root}donkeybox" 'donkeybox.conf') 'TEST_GUESTS=fake'
        { Assert-DbxRealStick $Root } | Should -Throw '*TEST_*'
    }
    It 'stops on any TEST_ line, also with export in front' {
        Set-Content "${Root}donkeybox.conf" '  export TEST_PASSWORD=abc'
        { Assert-DbxRealStick $Root } | Should -Throw
    }
    It 'removes the practice SSH key' {
        Set-Content "${Root}donkeybox-test.pub" 'ssh-ed25519 AAAA test'
        Assert-DbxRealStick $Root
        Test-Path "${Root}donkeybox-test.pub" | Should -BeFalse
    }
    It 'does not count a comment that only mentions TEST_ settings' {
        Set-Content "${Root}donkeybox.conf" '# practice runs set TEST_MODE=yes'
        { Assert-DbxRealStick $Root } | Should -Not -Throw
    }
}

Describe 'test-vm.ps1 -SecureBoot on|off' {
    BeforeAll {
        $script:Log = Join-Path $TestDrive 'vbox.log'
        # The stub: records each call; showvminfo says the VM is off so the power-off wait ends at once.
        function Invoke-SB([string]$SecureBoot) {
            $Name = 'sbtest'; $Dir = Join-Path $TestDrive 'dir'; New-Item -ItemType Directory -Force (Join-Path $Dir $Name) | Out-Null
            $VBox = { $global:LASTEXITCODE = 0; Add-Content $script:Log ($args -join ' '); if ($args[0] -eq 'showvminfo') { 'VMState="poweroff"' } }
            function VBM { & $VBox @args }
            function Start-Sleep {}
            . ([scriptblock]::Create($script:SecureBootBlock))
        }
    }
    BeforeEach { Remove-Item $Log -ErrorAction SilentlyContinue; $script:Said = @() }
    It 'on, first time: powers off, enrolls Microsoft keys and the platform key, switches on, starts' {
        Remove-Item (Join-Path $TestDrive 'dir/sbtest/secureboot-keys-enrolled') -ErrorAction SilentlyContinue
        Invoke-SB on
        $l = Get-Content $Log
        ($l | Select-String 'poweroff').Count | Should -BeGreaterThan 0
        $i = { param($p) [array]::IndexOf($l, ($l | Where-Object { $_ -like $p } | Select-Object -First 1)) }
        (& $i 'modifynvram sbtest enrollmssignatures') | Should -BeGreaterThan (& $i 'controlvm sbtest poweroff')
        (& $i 'modifynvram sbtest enrollorclpk') | Should -BeGreaterThan (& $i 'modifynvram sbtest enrollmssignatures')
        (& $i 'modifynvram sbtest secureboot --enable') | Should -BeGreaterThan (& $i 'modifynvram sbtest enrollorclpk')
        $l[-1] | Should -Be 'startvm sbtest'
    }
    It 'on, second time: keys are not enrolled again' {
        Invoke-SB on
        Get-Content $Log | Where-Object { $_ -like '*enroll*' } | Should -BeNullOrEmpty
        Get-Content $Log | Should -Contain 'modifynvram sbtest secureboot --enable'
    }
    It 'off: switches it off, keeps the keys, starts the VM' {
        Invoke-SB off
        $l = Get-Content $Log
        $l | Should -Contain 'modifynvram sbtest secureboot --disable'
        $l | Where-Object { $_ -like '*enroll*' } | Should -BeNullOrEmpty
        $l[-1] | Should -Be 'startvm sbtest'
    }
}

Describe 'test-vm.ps1 -SecureBootTest' {
    It 'asks for the blue key screen in the practice conf and attaches a blank old drive on SATA port 3' {
        $src = Get-Content -Raw (Join-Path $PSScriptRoot '..\test-vm.ps1')
        $src | Should -Match 'if \(\$SecureBootTest\) \{ \$conf \+= "SB_MOK=yes'
        $src | Should -Match 'storageattach \$Name --storagectl SATA --port 3 --device 0 --type hdd --medium \$old'
        $src | Should -Match '--portcount 4'
    }
}

Describe 'test-vm.ps1 -Remove after a run from a practice disk image (Gamma, Dec 31)' {
    BeforeAll {
        $if = Lift 'test-vm.ps1' { param($a) $a -is [Management.Automation.Language.IfStatementAst] -and $a.Clauses[0].Item1.Extent.Text -eq '$Remove' }
        $script:RemoveBlock = $if[0].Extent.Text
        function Invoke-Remove([switch]$FromImage) {
            $Name = 'sbtest'; $Dir = Join-Path $TestDrive 'rm'; Remove-Item $Dir -Recurse -Force -ErrorAction SilentlyContinue; New-Item -ItemType Directory -Force (Join-Path $Dir $Name) | Out-Null
            Set-Content (Join-Path $Dir 'stick.vmdk') 'shared'
            if ($FromImage) { Set-Content (Join-Path $Dir "$Name/from-image.txt") 'x.vhd' }
            $VBox = { $global:LASTEXITCODE = 0 }; $Remove = $true
            $script:Calls = @()
            function Start-Sleep {}; function Detach-Cache {}; function Drop-Medium { }
            function Stop-StickHold { $script:Calls += 'Stop-StickHold' }
            function Get-Disk { $script:Calls += 'Get-Disk' }
            function Set-Disk { $script:Calls += 'Set-Disk' }
            . ([scriptblock]::Create($script:RemoveBlock))
        }
    }
    It 'from a disk image: keeps the shared stick.vmdk, no stick hold, no USB disks touched' {
        Invoke-Remove -FromImage
        Test-Path (Join-Path $TestDrive 'rm/stick.vmdk') | Should -BeTrue
        $script:Calls | Should -BeNullOrEmpty
    }
    It 'from the USB stick: as before (its .vmdk goes, the stick is given back)' {
        Invoke-Remove
        Test-Path (Join-Path $TestDrive 'rm/stick.vmdk') | Should -BeFalse
        $script:Calls | Should -Contain 'Stop-StickHold'
    }
    It 'a run from a disk image never drops the shared stick.vmdk, and marks the VM for -Remove; stand-ins need 60 GB, not 150' {
        $src = Get-Content -Raw (Join-Path $PSScriptRoot '..\test-vm.ps1')
        $src | Should -Match "if \(\`$TargetImage\) \{ \`$rawVmdk = \`$TargetImage \}"
        $src | Should -Match "else \{ Drop-Medium \`$rawVmdk;"
        $src | Should -Match "from-image.txt'\) \`$TargetImage"
        $src | Should -Match "if \(\`$Guests -eq 'fake'\) \{ 60GB \}"
    }
}
