# Pester 5 tests for Get-Download's SHA256 check in windows/donkeybox.ps1 (review M6: pinned MAME and Python).
# The function is lifted out of the script by its syntax tree; the network part (Get-DownloadOnce) is stubbed.
#   Invoke-Pester .\windows\tests\pinned-download.Tests.ps1 -Output Detailed

BeforeAll {
    $src = Get-Content -Raw (Join-Path $PSScriptRoot '..\donkeybox.ps1')
    $ast = [Management.Automation.Language.Parser]::ParseInput($src, [ref]$null, [ref]$null)
    $fn = $ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Get-Download' }, $true)[0]
    . ([scriptblock]::Create($fn.Extent.Text))
    function Get-DownloadOnce($Url, $Out) { [IO.File]::WriteAllText($Out, 'abc') }   # "downloads" the bytes abc
    function Say { }
    $script:Abc = 'BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD'
}

Describe 'Get-Download with a pinned SHA256' {
    BeforeEach { $script:Out = Join-Path ([IO.Path]::GetTempPath()) "dbx-pin-$([guid]::NewGuid()).bin" }
    AfterEach { Remove-Item $script:Out -ErrorAction SilentlyContinue }
    It 'keeps a file that matches (any letter case)' {
        Get-Download 'https://x/f' $script:Out $script:Abc.ToLower()
        Test-Path $script:Out | Should -BeTrue
    }
    It 'deletes a file that does not match and stops' {
        { Get-Download 'https://x/f' $script:Out ('0' * 64) } | Should -Throw '*SHA256 MISMATCH*'
        Test-Path $script:Out | Should -BeFalse
    }
    It 'checks nothing without a hash (as before)' {
        Get-Download 'https://x/f' $script:Out
        Test-Path $script:Out | Should -BeTrue
    }
}

Describe 'Pinned downloads in the Windows installer' {
    It 'MAME and the embedded Python are fetched with their hash, MAME from one release' {
        $src | Should -Match "Get-Download \`$MameUrl \`$sfx \`$MameSha256"
        $src | Should -Match 'Get-Download \$PyEmbed "\$Work\\python-embed\.zip" \$PyEmbedSha256'
        $src | Should -Not -Match 'mamedev/mame/releases/latest'
    }
}
