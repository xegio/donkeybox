# Pester 5 tests for Stop-DbxGame in windows/donkeybox.ps1: the Donkey Kong game (MAME) and the DonkeyBox window
# close when the stick build ends, passed or failed (Beast, Jan 1: three leftover game windows on Gamma).
# The function is lifted out of the script by its syntax tree; stand-in processes play MAME and the window.
#   Invoke-Pester .\windows\tests\close-game.Tests.ps1 -Output Detailed

BeforeAll {
    $script:src = Get-Content -Raw (Join-Path $PSScriptRoot '..\donkeybox.ps1')
    $ast = [Management.Automation.Language.Parser]::ParseInput($script:src, [ref]$null, [ref]$null)
    $fn = $ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Stop-DbxGame' }, $true)[0]
    . ([scriptblock]::Create($fn.Extent.Text))
    function Start-StandIn { if ($IsWindows -or $null -eq $IsWindows) { Start-Process powershell -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 300' -PassThru -WindowStyle Hidden } else { Start-Process sleep -ArgumentList 300 -PassThru } }
}

Describe 'Stop-DbxGame' {
    BeforeEach {
        $script:Ui = Join-Path ([IO.Path]::GetTempPath()) ("dbx-ui-" + [guid]::NewGuid()); New-Item -ItemType Directory $script:Ui | Out-Null
        $Ui = $script:Ui
    }
    AfterEach { Remove-Item $script:Ui -Recurse -Force -ErrorAction SilentlyContinue }

    It 'closes the game and the DonkeyBox window' {
        $script:MameProc = Start-StandIn
        $win = Start-StandIn; Set-Content (Join-Path $Ui 'active') $win.Id
        Stop-DbxGame
        Start-Sleep -Milliseconds 300
        Get-Process -Id $win.Id -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        (Get-Process | Where-Object Id -eq $script:MameProc.Id) | Should -BeNullOrEmpty
        Test-Path (Join-Path $Ui 'active') | Should -BeFalse
    }
    It 'does nothing harmful when the game was never started or is already closed' {
        $script:MameProc = $null
        { Stop-DbxGame } | Should -Not -Throw
        $p = Start-StandIn; Stop-Process -Id $p.Id -Force; Start-Sleep -Milliseconds 200; $script:MameProc = $p
        { Stop-DbxGame } | Should -Not -Throw
    }
    It 'runs at every end of a build: failure (trap), -Refresh, and a finished stick' {
        $script:src | Should -Match '(?s)trap \{.*?Stop-DbxGame.*?break'
        $script:src | Should -Match 'Stop-DbxGame\s+if \(\$script:Attached\) \{ Dismount-DiskImage -ImagePath \$script:Attached \| Out-Null \}\s+if \(\$Log\) \{ Stop-Transcript \| Out-Null \}; return'
        $script:src | Should -Match '(?m)^Stop-DbxGame\s+# the build is done'
        $script:src | Should -Match '\$script:MameProc = \$mame'
    }
}
