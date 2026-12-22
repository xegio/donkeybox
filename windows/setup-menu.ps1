# DonkeyBox setup menu, Windows stage: the same girder stage and the same choices as the live session's
# (scripts/lib/menu.sh), in the PowerShell console, before the stick is built.
# Up/Down (or W/S, K/J) climb, Space or Enter hops to flip a choice, Enter on START goes, Q quits.
#
# The menu only writes settings: a block of donkeybox.conf lines that Stage 0 puts in the stick's own donkeybox.conf
# (the live session reads that file over the kit's). The block ends with MENU=no, so the live session doesn't ask again.
# Stage 0 also leaves out of the payload what you switched off (no 17 GB macOS installer when the macOS VM is off).
# A rebuild shows the menu again with your last choices; MENU=no written by hand in the stick's conf, TEST_MODE=yes,
# -Yes or -NoMenu skip it.
#
# Plain ASCII on purpose: Windows PowerShell 5.1 reads a BOM-less script as ANSI, and the console font may lack
# box-drawing characters. Original art; no Nintendo sprites (the repo is public).
#
# Dot-sourced by windows/donkeybox.ps1. Functions with no console work (everything but Show-DbxSetupMenu) are
# covered by windows/tests/setup-menu.Tests.ps1 (Pester).

# Constants as functions, not script-scope variables: this file is dot-sourced from a script run through irm | iex
# and from Pester, and a function's answer doesn't depend on which scope did the dot-sourcing.
function Get-DbxMenuKeys   { @('ENABLE_WINDOWS', 'ENABLE_MACOS', 'MACOS_VERSION', 'ENABLE_AI', 'AI_MODELS', 'CABINET_PANEL') }
function Get-DbxMenuLabels { @('Windows 11 VM', 'macOS VM', 'macOS version', 'AI workbench', 'AI models', 'Donkey Kong side panel') }
function Get-DbxMenuMarks  { @('# ---- from the Windows setup menu ----', '# ---- end of the Windows setup menu ----') }

function Get-DbxMenuOptions([string]$Key) {   # choices per key, first one is the default
    switch ($Key) {
        'MACOS_VERSION' { return @('tahoe', 'sequoia') }
        'AI_MODELS'     { if ($script:DbxMenuCustom) { return @('load-it-up', 'medium', 'small', 'custom') }; return @('load-it-up', 'medium', 'small') }
        default         { return @('yes', 'no') }
    }
}

function Get-DbxMenuHint([string]$Key, [string]$Value) {
    switch ("${Key}:$Value") {
        'ENABLE_WINDOWS:yes'    { return 'unattended, your firmware key if the PC has one' }
        'ENABLE_MACOS:yes'      { return "no GPU acceleration; see Apple's license" }
        'MACOS_VERSION:tahoe'   { return 'macOS 26, the last Intel release' }
        'MACOS_VERSION:sequoia' { return 'macOS 15' }
        'ENABLE_AI:yes'         { return 'Ollama + Open WebUI (+ Lemonade on AMD)' }
        'AI_MODELS:load-it-up'  { return '6 models, about 80 GB' }
        'AI_MODELS:medium'      { return '3 models, about 20 GB' }
        'AI_MODELS:small'       { return '2 small models, about 3 GB' }
        'AI_MODELS:custom'      { $m = [string]$script:DbxMenuCustom; return "your list from donkeybox.conf: $($m.Substring(0, [Math]::Min(40, $m.Length)))" }
        'CABINET_PANEL:yes'     { return 'install progress next to the game' }
    }
    if ($Value -eq 'no') { return 'skipped' }
    return ''
}

function Get-DbxMenuModels([string]$Preset) {   # preset -> OLLAMA_MODELS, the same lists as menu.sh
    switch ($Preset) {
        'small'  { return 'llama3.2:3b nomic-embed-text' }
        'medium' { return 'gpt-oss:20b llama3.1:8b nomic-embed-text' }
        'custom' { if ($script:DbxMenuCustom) { return [string]$script:DbxMenuCustom }; return 'gpt-oss:20b qwen3:30b qwen3-coder:30b gemma3:27b llama3.1:8b nomic-embed-text' }
        default  { return 'gpt-oss:20b qwen3:30b qwen3-coder:30b gemma3:27b llama3.1:8b nomic-embed-text' }
    }
}

# A model list of your own in donkeybox.conf (not one of the presets): the menu shows it as "custom" and keeps it,
# like menu.sh. (It used to count as load-it-up and was replaced with 6 models, about 80 GB.) Set by Get-DbxMenuDefaults.
$script:DbxMenuCustom = ''
function Get-DbxMenuPreset([string]$Models) {   # OLLAMA_MODELS -> preset, or 'custom' for a list of your own
    foreach ($p in 'small', 'medium', 'load-it-up') { if ($Models -eq (Get-DbxMenuModels $p)) { return $p } }
    if (-not $Models.Trim()) { return 'load-it-up' }
    return 'custom'
}

# KEY=VALUE lines (bash syntax, as donkeybox.conf writes them) -> ordered table. Later lines win, like sourcing.
# Quoted values keep everything inside the quotes; unquoted ones end at whitespace (so "yes   # comment" is yes).
function ConvertFrom-DbxConf([string]$Text) {
    $conf = [ordered]@{}
    if (-not $Text) { return $conf }
    foreach ($line in ($Text -replace "`r", '') -split "`n") {
        if ($line -match '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(?:"([^"]*)"|''([^'']*)''|([^\s#]*))') {
            $v = if ($Matches[2] -ne $null) { $Matches[2] } elseif ($Matches[3] -ne $null) { $Matches[3] } else { $Matches[4] }
            $conf[$Matches[1]] = $v
        }
    }
    return $conf
}

# The text of a stick conf without an earlier menu block (the menu writes a fresh one). LF line endings: bash reads it.
function Remove-DbxMenuBlock([string]$Text) {
    if (-not $Text) { return '' }
    $out = New-Object System.Collections.Generic.List[string]; $inside = $false; $marks = Get-DbxMenuMarks
    foreach ($line in ($Text -replace "`r", '') -split "`n") {
        if ($line -eq $marks[0]) { $inside = $true; continue }
        if ($inside -and $line -eq $marks[1]) { $inside = $false; continue }
        if (-not $inside) { $out.Add($line) }
    }
    $t = ($out -join "`n").TrimEnd("`n")
    if ($t) { $t += "`n" }
    return $t
}

# Why the menu doesn't show ('' = it shows). The stick's conf counts only outside an earlier menu block, since a
# block always ends with MENU=no and would otherwise switch the menu off for good.
function Get-DbxMenuSkip([switch]$Yes, [switch]$NoMenu, [string]$StickConf = '') {
    if ($NoMenu) { return '-NoMenu' }
    if ($Yes) { return '-Yes: no questions' }
    $own = ConvertFrom-DbxConf (Remove-DbxMenuBlock $StickConf)
    if ($own['MENU'] -eq 'no') { return "MENU=no in the stick's donkeybox.conf" }
    if ($own['TEST_MODE'] -eq 'yes') { return "TEST_MODE=yes in the stick's donkeybox.conf" }
    return ''
}

# Starting choices: the kit's donkeybox.conf, then the stick's own conf (an earlier menu block included).
function Get-DbxMenuDefaults([string]$KitConf = '', [string]$StickConf = '') {
    $all = ConvertFrom-DbxConf $KitConf
    $script:DbxMenuCustom = ''
    $stick = ConvertFrom-DbxConf $StickConf
    foreach ($k in $stick.Keys) { $all[$k] = $stick[$k] }
    $c = [ordered]@{}
    $keys = Get-DbxMenuKeys
    foreach ($k in $keys) {
        if ($k -eq 'AI_MODELS') { continue }
        $opts = Get-DbxMenuOptions $k
        $c[$k] = if ($opts -contains $all[$k]) { $all[$k] } else { $opts[0] }
    }
    $c['AI_MODELS'] = if ($all.Contains('AI_MODELS') -and ((Get-DbxMenuOptions 'AI_MODELS') -contains $all['AI_MODELS'])) { $all['AI_MODELS'] }
                      elseif ($all.Contains('OLLAMA_MODELS')) { Get-DbxMenuPreset $all['OLLAMA_MODELS'] } else { 'load-it-up' }
    if ($c['AI_MODELS'] -eq 'custom') { $script:DbxMenuCustom = ([string]$all['OLLAMA_MODELS']).Trim() }
    $ordered = [ordered]@{}; foreach ($k in $keys) { $ordered[$k] = $c[$k] }
    return $ordered
}

function Step-DbxMenuChoice($Choices, [string]$Key) {   # flip KEY to its next option (wraps around)
    $opts = @(Get-DbxMenuOptions $Key)
    $i = [array]::IndexOf($opts, [string]$Choices[$Key])
    $Choices[$Key] = $opts[($i + 1) % $opts.Count]
}

function Test-DbxMenuRowActive($Choices, [string]$Key) {   # the macOS version and AI models rows only count when their VM / stack is on
    if ($Key -eq 'MACOS_VERSION') { return $Choices['ENABLE_MACOS'] -eq 'yes' }
    if ($Key -eq 'AI_MODELS') { return $Choices['ENABLE_AI'] -eq 'yes' }
    return $true
}

# The donkeybox.conf block for the stick (LF line endings). AI_MODELS goes in as OLLAMA_MODELS, like menu.sh.
function Format-DbxMenuBlock($Choices, [datetime]$When = (Get-Date)) {
    $l = New-Object System.Collections.Generic.List[string]
    $marks = Get-DbxMenuMarks
    $l.Add($marks[0])
    $l.Add("# Picked on $($When.ToString('yyyy-MM-dd HH:mm')) in Stage 0. Build the stick again to change them.")
    foreach ($k in 'ENABLE_WINDOWS', 'ENABLE_MACOS', 'MACOS_VERSION', 'ENABLE_AI', 'CABINET_PANEL') { $l.Add("$k=$($Choices[$k])") }
    $l.Add("OLLAMA_MODELS=`"$(Get-DbxMenuModels $Choices['AI_MODELS'])`"")
    $l.Add('MENU=no                  # picked here already: the live session does not ask again')
    $l.Add($marks[1])
    return ($l -join "`n") + "`n"
}

# A stick conf with the old menu block swapped for the new one (the block goes last, so it wins).
function Join-DbxConf([string]$StickConf, [string]$Block) {
    $base = Remove-DbxMenuBlock $StickConf
    if ($base) { return $base + "`n" + $Block }
    return $Block
}

# payload.py --only items for these choices; $null = everything (no switch passed, as before the menu).
function Get-DbxPayloadItems($Choices) {
    if (-not $Choices) { return $null }
    $items = New-Object System.Collections.Generic.List[string]
    foreach ($i in 'ubuntu', 'windows', 'virtio', 'macos', 'mame', 'claude', 'apt', 'ai') {
        if ($Choices['ENABLE_WINDOWS'] -eq 'no' -and $i -in 'windows', 'virtio') { continue }
        if ($Choices['ENABLE_MACOS'] -eq 'no' -and $i -eq 'macos') { continue }
        $items.Add($i)
    }
    if ($items.Count -eq 8) { return $null }
    return , $items.ToArray()
}

function Get-DbxMenuSummary($Choices) {
    $mac = $Choices['ENABLE_MACOS']; if ($mac -eq 'yes') { $mac = "yes ($($Choices['MACOS_VERSION']))" }
    $ai = $Choices['ENABLE_AI']; if ($ai -eq 'yes') { $ai = "yes ($($Choices['AI_MODELS']))" }
    return "Setup: Windows $($Choices['ENABLE_WINDOWS']), macOS $mac, AI $ai, side panel $($Choices['CABINET_PANEL'])"
}

function Test-DbxConsole {   # a real console with a keyboard (not ISE, not redirected, not a background job)
    try { return ($Host.Name -eq 'ConsoleHost') -and -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected }
    catch { return $false }
}

function Write-DbxMenuFrame($Choices, [int]$Cursor, [bool]$Hop) {
    $keys = Get-DbxMenuKeys; $labels = Get-DbxMenuLabels; $n = $keys.Count
    try { [Console]::SetCursorPosition(0, 0) } catch { Clear-Host }
    $w = 0; try { $w = [Console]::WindowWidth - 1 } catch { $w = 100 }
    $put = { param($t, $c = 'Gray', [switch]$Same) $t = "$t"; if ($w -gt 0 -and $t.Length -gt $w) { $t = $t.Substring(0, $w) }
             if ($Same) { Write-Host $t -ForegroundColor $c -NoNewline } else { Write-Host $t.PadRight([math]::Max($w, 0)) -ForegroundColor $c } }
    & $put '   +==========================================================+' Red
    Write-Host '   |   ' -ForegroundColor Red -NoNewline; Write-Host 'D O N K E Y B O X' -ForegroundColor Yellow -NoNewline
    Write-Host '   pick what goes on this laptop      ' -NoNewline; & $put '|' Red
    & $put '   +==========================================================+' Red
    & $put ''
    & $put '         .-"-.   (@) (@) (@)' Yellow
    & $put '        ( o o )__/' Yellow
    for ($i = 0; $i -le $n; $i++) {
        $who = '     '; $row = '     '
        if ($i -eq $Cursor) { if ($Hop) { $who = ' \o/ ' } else { $row = '  o  ' } }
        & $put "   $who" Cyan
        Write-Host "   " -NoNewline; Write-Host $row -ForegroundColor Cyan -NoNewline; Write-Host ' H=H=H= ' -ForegroundColor Red -NoNewline
        if ($i -lt $n) {
            $key = $keys[$i]
            $val = if (Test-DbxMenuRowActive $Choices $key) { [string]$Choices[$key] } else { '-' }
            Write-Host ('{0,-24} ' -f $labels[$i]) -NoNewline
            Write-Host ('[ {0,-10} ]' -f $val) -ForegroundColor $(if ($val -eq 'no' -or $val -eq '-') { 'DarkGray' } else { 'Green' }) -NoNewline
            & $put "  $(Get-DbxMenuHint $key $val)" DarkGray
        } else {
            & $put '> START BUILDING THE STICK' Yellow
        }
    }
    & $put ''
    & $put '   Up/Down: climb   Space or Enter: hop to flip   Enter on START: go   Q: quit' DarkGray
}

# The girder stage. Returns the choices (ordered table), or $null when there is no console to show it in.
# Q throws: Stage 0 runs it before anything is erased, so nothing has changed yet.
function Show-DbxSetupMenu($Defaults) {
    if (-not (Test-DbxConsole)) { return $null }
    $keys = Get-DbxMenuKeys
    $c = [ordered]@{}; foreach ($k in $keys) { $c[$k] = $Defaults[$k] }
    $n = $keys.Count; $cur = 0
    $vis = $true; try { $vis = [Console]::CursorVisible; [Console]::CursorVisible = $false } catch { }
    try {
        Clear-Host
        while ($true) {
            Write-DbxMenuFrame $c $cur $false
            $k = [Console]::ReadKey($true)
            switch ($k.Key) {
                { $_ -in 'UpArrow', 'W', 'K' }   { if ($cur -gt 0) { $cur-- }; continue }
                { $_ -in 'DownArrow', 'S', 'J' } { if ($cur -lt $n) { $cur++ }; continue }
                'Q' { throw 'Setup cancelled from the menu. Nothing changed.' }
                { $_ -in 'Spacebar', 'Enter' } {
                    if ($cur -eq $n) { if ($k.Key -eq 'Enter') { break } else { continue } }   # START needs Enter
                    $key = $keys[$cur]
                    if (-not (Test-DbxMenuRowActive $c $key)) { continue }
                    Write-DbxMenuFrame $c $cur $true; Start-Sleep -Milliseconds 150
                    Step-DbxMenuChoice $c $key
                    continue
                }
            }
            if ($cur -eq $n -and $k.Key -eq 'Enter') { break }
        }
        Write-Host ''
        for ($i = 0; $i -lt 40; $i += 2) { Write-Host ("`r   " + (' ' * $i)) -NoNewline; Write-Host '(@) ' -ForegroundColor Yellow -NoNewline; Start-Sleep -Milliseconds 30 }
        Write-Host ''
    } finally { try { [Console]::CursorVisible = $vis } catch { } }
    return $c
}
