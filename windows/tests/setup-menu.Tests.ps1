# Pester 5 tests for windows/setup-menu.ps1 (everything but the interactive girder stage).
# Run on Windows:  Install-Module Pester -MinimumVersion 5 -Scope CurrentUser -SkipPublisherCheck   (once)
#                  Invoke-Pester .\windows\tests\setup-menu.Tests.ps1 -Output Detailed
# Also runs under PowerShell 7 on Linux (pwsh), since nothing here touches a disk or the console.

BeforeAll {
    . (Join-Path $PSScriptRoot '..\setup-menu.ps1')
    $script:Kit = Get-Content (Join-Path $PSScriptRoot '..\..\donkeybox.conf') -Raw
}

Describe 'ConvertFrom-DbxConf' {
    It 'reads bash-style lines: quoted, unquoted, comments, CRLF, later lines win' {
        $c = ConvertFrom-DbxConf "A=yes   # note`r`nB=`"x y`"`n# C=no`nD='q'`nA=no`n  export E=1"
        $c['A'] | Should -Be 'no'
        $c['B'] | Should -Be 'x y'
        $c.Contains('C') | Should -BeFalse
        $c['D'] | Should -Be 'q'
        $c['E'] | Should -Be '1'
    }
    It 'gives an empty table for empty text' { (ConvertFrom-DbxConf '').Count | Should -Be 0 }
}

Describe 'Remove-DbxMenuBlock and Join-DbxConf' {
    It 'swaps an earlier block for the new one and keeps the hand-written lines' {
        $old = "TEST_PASSWORD=x`r`n" + (Format-DbxMenuBlock ([ordered]@{ ENABLE_WINDOWS = 'yes'; ENABLE_MACOS = 'yes'; MACOS_VERSION = 'tahoe'; ENABLE_AI = 'yes'; AI_MODELS = 'small'; CABINET_PANEL = 'yes' }))
        $new = Format-DbxMenuBlock ([ordered]@{ ENABLE_WINDOWS = 'no'; ENABLE_MACOS = 'yes'; MACOS_VERSION = 'sequoia'; ENABLE_AI = 'no'; AI_MODELS = 'medium'; CABINET_PANEL = 'no' })
        $t = Join-DbxConf $old $new
        $t | Should -Not -Match "`r"
        ([regex]::Matches($t, [regex]::Escape('# ---- from the Windows setup menu ----'))).Count | Should -Be 1
        $c = ConvertFrom-DbxConf $t
        $c['TEST_PASSWORD'] | Should -Be 'x'
        $c['ENABLE_WINDOWS'] | Should -Be 'no'
        $c['MACOS_VERSION'] | Should -Be 'sequoia'
        $c['OLLAMA_MODELS'] | Should -Be (Get-DbxMenuModels 'medium')
        $c['MENU'] | Should -Be 'no'
    }
    It 'writes just the block when the stick had no conf' {
        $b = Format-DbxMenuBlock ([ordered]@{ ENABLE_WINDOWS = 'yes'; ENABLE_MACOS = 'no'; MACOS_VERSION = 'tahoe'; ENABLE_AI = 'yes'; AI_MODELS = 'load-it-up'; CABINET_PANEL = 'yes' })
        Join-DbxConf '' $b | Should -Be $b
    }
}

Describe 'Get-DbxMenuSkip' {
    It 'shows the menu by default' { Get-DbxMenuSkip | Should -Be '' }
    It 'skips with -Yes or -NoMenu' {
        Get-DbxMenuSkip -Yes | Should -Not -Be ''
        Get-DbxMenuSkip -NoMenu | Should -Not -Be ''
    }
    It 'skips for MENU=no or TEST_MODE=yes written by hand' {
        Get-DbxMenuSkip -StickConf "MENU=no`n" | Should -Match 'MENU=no'
        Get-DbxMenuSkip -StickConf "TEST_MODE=yes`n" | Should -Match 'TEST_MODE'
    }
    It "does not let its own block's MENU=no switch the menu off for good" {
        $b = Format-DbxMenuBlock (Get-DbxMenuDefaults $script:Kit '')
        Get-DbxMenuSkip -StickConf $b | Should -Be ''
    }
}

Describe 'Get-DbxMenuDefaults' {
    It "starts from the kit's donkeybox.conf" {
        $d = Get-DbxMenuDefaults $script:Kit ''
        @($d.Keys) | Should -Be @('ENABLE_WINDOWS', 'ENABLE_MACOS', 'MACOS_VERSION', 'ENABLE_AI', 'AI_MODELS', 'CABINET_PANEL')
        $d['ENABLE_WINDOWS'] | Should -Be 'yes'
        $d['AI_MODELS'] | Should -Be 'load-it-up'
    }
    It "takes the stick's last choices, models as their preset" {
        $d = Get-DbxMenuDefaults $script:Kit "ENABLE_MACOS=no`nOLLAMA_MODELS=`"$(Get-DbxMenuModels 'small')`"`n"
        $d['ENABLE_MACOS'] | Should -Be 'no'
        $d['AI_MODELS'] | Should -Be 'small'
    }
    It 'ignores a value the menu cannot show' { (Get-DbxMenuDefaults "ENABLE_AI=maybe`n" '')['ENABLE_AI'] | Should -Be 'yes' }
}

Describe 'Step-DbxMenuChoice and Test-DbxMenuRowActive' {
    It 'cycles through the options and wraps' {
        $c = [ordered]@{ AI_MODELS = 'load-it-up' }
        Step-DbxMenuChoice $c 'AI_MODELS'; $c['AI_MODELS'] | Should -Be 'medium'
        Step-DbxMenuChoice $c 'AI_MODELS'; $c['AI_MODELS'] | Should -Be 'small'
        Step-DbxMenuChoice $c 'AI_MODELS'; $c['AI_MODELS'] | Should -Be 'load-it-up'
    }
    It 'locks the version and models rows when their VM or stack is off' {
        $c = [ordered]@{ ENABLE_MACOS = 'no'; ENABLE_AI = 'yes' }
        Test-DbxMenuRowActive $c 'MACOS_VERSION' | Should -BeFalse
        Test-DbxMenuRowActive $c 'AI_MODELS' | Should -BeTrue
        Test-DbxMenuRowActive $c 'ENABLE_WINDOWS' | Should -BeTrue
    }
}

Describe 'Get-DbxPayloadItems' {
    It 'passes nothing (everything) with no choices or with both VMs on' {
        Get-DbxPayloadItems $null | Should -BeNullOrEmpty
        Get-DbxPayloadItems ([ordered]@{ ENABLE_WINDOWS = 'yes'; ENABLE_MACOS = 'yes' }) | Should -BeNullOrEmpty
    }
    It 'leaves out what a switched-off VM needs' {
        # through a variable: the function returns the list as one object (for '$only = ...'), and Pester 6 compares
        # piped input as given (Pester 5 unwrapped it)
        $noWin = Get-DbxPayloadItems ([ordered]@{ ENABLE_WINDOWS = 'no'; ENABLE_MACOS = 'yes' })
        $noWin | Should -Be @('ubuntu', 'macos', 'mame', 'claude', 'apt', 'ai')
        $noMac = Get-DbxPayloadItems ([ordered]@{ ENABLE_WINDOWS = 'yes'; ENABLE_MACOS = 'no' })
        $noMac | Should -Be @('ubuntu', 'windows', 'virtio', 'mame', 'claude', 'apt', 'ai')
    }
}

Describe 'A model list of your own' {
    AfterEach { $script:DbxMenuCustom = '' }
    It 'shows as custom and is written back unchanged' {
        $d = Get-DbxMenuDefaults "OLLAMA_MODELS=`"gpt-oss:20b`"`n" ''
        $d['AI_MODELS'] | Should -Be 'custom'
        (Get-DbxMenuOptions 'AI_MODELS') | Should -Contain 'custom'
        Format-DbxMenuBlock $d | Should -Match ([regex]::Escape('OLLAMA_MODELS="gpt-oss:20b"'))
    }
    It 'keeps the presets one hop away, and shows them as presets' {
        $d = Get-DbxMenuDefaults "OLLAMA_MODELS=`"gpt-oss:20b`"`n" ''
        Step-DbxMenuChoice $d 'AI_MODELS'; $d['AI_MODELS'] | Should -Be 'load-it-up'
        (Get-DbxMenuDefaults "OLLAMA_MODELS=`"$(Get-DbxMenuModels 'small')`"`n" '')['AI_MODELS'] | Should -Be 'small'
        (Get-DbxMenuOptions 'AI_MODELS') | Should -Not -Contain 'custom'
    }
}

Describe 'The live menu and this one agree' {
    It 'has the same keys, options and model lists as scripts/lib/menu.sh' {
        $sh = Get-Content (Join-Path $PSScriptRoot '..\..\scripts\lib\menu.sh') -Raw
        $sh | Should -Match ([regex]::Escape('_MENU_KEYS=(' + ((Get-DbxMenuKeys) -join ' ') + ')'))
        foreach ($p in 'small', 'medium') { $sh | Should -Match ([regex]::Escape("$p) echo `"$(Get-DbxMenuModels $p)`"")) }
        $sh | Should -Match ([regex]::Escape("*) echo `"$(Get-DbxMenuModels 'load-it-up')`""))
        $sh | Should -Match ([regex]::Escape('MACOS_VERSION) echo "' + ((Get-DbxMenuOptions 'MACOS_VERSION') -join ' ') + '"'))
        $sh | Should -Match ([regex]::Escape('AI_MODELS) echo "' + ((Get-DbxMenuOptions 'AI_MODELS') -join ' ') + '${_MENU_CUSTOM:+ custom}"'))
    }
}
