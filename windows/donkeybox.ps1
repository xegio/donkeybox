# DonkeyBox Stage 0: run on the factory Windows of a new laptop. Needs: internet, a blank USB stick (16 GB+), your dkong.zip.
# This one file carries the whole DonkeyBox kit inside it.
#
# One-liner (Administrator PowerShell):
# irm https://raw.githubusercontent.com/xegio/donkeybox/main/dist/donkeybox.ps1 | iex
# Or from a file:   powershell -ExecutionPolicy Bypass -File .\donkeybox.ps1
#
# Dumb on purpose: asks for the ROM, starts Donkey Kong (downloads MAME for Windows), builds the Ubuntu live stick with the kit and ROM on it, reboots into it.
# Nothing on the laptop's SSD is touched. Firmware key, SSD wipe and installs happen in the live session.
#
# STATUS: 0.1.0-alpha, UNTESTED. Build with tools/bundle.sh; dist/donkeybox.ps1 is the one to use.
$ErrorActionPreference = 'Stop'
trap {   # say exactly where it broke, so a photo of the error is enough to fix it
    Write-Host ("DonkeyBox stopped at script line {0}: {1}" -f $_.InvocationInfo.ScriptLineNumber, "$($_.InvocationInfo.Line)".Trim()) -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    break
}
$Seed     = $PSScriptRoot                          # empty when run through irm | iex
$Work     = Join-Path $env:LOCALAPPDATA 'DonkeyBox'   # laptop SSD: downloads + a safe copy of the ROM
$Release  = 'https://releases.ubuntu.com/24.04'
$Kit      = '@@DONKEYBOX_KIT@@'                       # base64 zip of the repo, filled in by tools/bundle.sh

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this from PowerShell opened as Administrator.'
}
if ($Kit.StartsWith('@@')) { throw 'This is the unbundled template. Use dist/donkeybox.ps1 (built by tools/bundle.sh).' }

# ---------- helpers: messages, live meters, and the Donkey Kong cabinet panel ----------
$StatusFile = Join-Path $Work 'status.txt'          # read by the DonkeyBox MAME plugin (side panel)
$script:PanelStatus = 'Stage 0 (Windows)'; $script:PanelLog = New-Object System.Collections.Generic.List[string]
function Set-Panel([string]$Label = '', [int]$Pct = 0, [string]$Detail = '', [string]$Floor = '0/2') {
    try {
        $lines = @($script:PanelStatus, $Label, $Pct, $Detail, $Floor) + $script:PanelLog
        $txt = (($lines | ForEach-Object { "$_" -replace '[^\x20-\x7E]', '' }) -join "`n") + "`n"
        [IO.File]::WriteAllText("$StatusFile.tmp", $txt, [Text.Encoding]::ASCII)
        Move-Item "$StatusFile.tmp" $StatusFile -Force
    } catch { }
}
function Say($m, $c = 'Cyan') {
    Write-Host ("[{0}] {1}" -f (Get-Date -f HH:mm:ss), $m) -ForegroundColor $c
    $script:PanelLog.Add($m); while ($script:PanelLog.Count -gt 12) { $script:PanelLog.RemoveAt(0) }
    Set-Panel
}
function Ask($q) {   # Read-Host that also flags the cabinet panel
    $prev = $script:PanelStatus; $script:PanelStatus = '>>> WAITING FOR YOU IN THE TERMINAL <<<'; Set-Panel
    $a = Read-Host $q; $script:PanelStatus = $prev; Set-Panel; $a
}
function Human([double]$b) { $u = 'B','KB','MB','GB','TB'; $i = 0; while ($b -ge 1024 -and $i -lt 4) { $b /= 1024; $i++ }; if ($i) { '{0:N2} {1}' -f $b, $u[$i] } else { "$b B" } }
function Fmt-T([double]$s) { if ($s -lt 0 -or [double]::IsInfinity($s) -or [double]::IsNaN($s)) { return '--:--' }; [TimeSpan]::FromSeconds([math]::Round($s)).ToString('h\:mm\:ss') }
# One-line girder meter:  Label [=======O--------]  42%  1.20 GB / 6.00 GB  25.3 MB/s  ETA 0:03:10
function Show-Meter($Label, [long]$Done, [long]$Total, [ref]$Ema, [ref]$Last, [switch]$Force) {
    $now = Get-Date; $dt = ($now - $Last.Value.t).TotalSeconds
    if (-not $Force -and $dt -lt 0.5) { return }
    if ($dt -gt 0) { $r = ($Done - $Last.Value.b) / $dt; $Ema.Value = if ($Ema.Value -le 0) { $r } else { 0.8 * $Ema.Value + 0.2 * $r } }
    $Last.Value = @{ t = $now; b = $Done }
    $pct = if ($Total -gt 0) { [math]::Min(100, [int](100 * $Done / $Total)) } else { 0 }
    $w = 30; $f = [int]($w * $pct / 100); $bar = ('=' * [math]::Max(0, $f - 1)) + $(if ($f) { 'O' } else { '' }) + ('-' * ($w - $f))
    $eta = if ($Ema.Value -gt 0 -and $Total -gt 0) { Fmt-T (($Total - $Done) / $Ema.Value) } else { '--:--' }
    $detail = '{0} / {1}  {2}/s  ETA {3}' -f (Human $Done), (Human $Total), (Human $Ema.Value), $eta
    Write-Host ("`r{0} [{1}] {2,3}%  {3}   " -f $Label, $bar, $pct, $detail) -NoNewline -ForegroundColor Yellow
    Set-Panel $Label $pct $detail
}
# Resumable download with a live meter.
function Get-Download($Url, $Out) {
    Add-Type -AssemblyName System.Net.Http
    $h = New-Object System.Net.Http.HttpClient; $h.Timeout = [TimeSpan]::FromHours(6)
    try {
        $have = if (Test-Path $Out) { (Get-Item $Out).Length } else { 0 }
        $head = $h.SendAsync((New-Object System.Net.Http.HttpRequestMessage 'Head', $Url)).Result
        [long]$total = 0
        if ($head.IsSuccessStatusCode -and $head.Content -and $head.Content.Headers.ContentLength) { $total = $head.Content.Headers.ContentLength }
        if ($total -le 0) { try { $wr = [Net.WebRequest]::Create($Url); $wr.Method = 'HEAD'; $r = $wr.GetResponse(); $total = $r.ContentLength; $r.Close() } catch { } }
        if ($total -gt 0 -and $have -eq $total) { Say "$(Split-Path -Leaf $Out) already downloaded" Green; return }
        if ($total -gt 0 -and $have -gt $total) { Remove-Item $Out; $have = 0 }
        $req = New-Object System.Net.Http.HttpRequestMessage 'Get', $Url
        if ($have) { $req.Headers.Range = New-Object System.Net.Http.Headers.RangeHeaderValue($have, $null) }
        $resp = $h.SendAsync($req, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).Result
        if ([int]$resp.StatusCode -eq 416 -and $have) { Say "$(Split-Path -Leaf $Out) already downloaded" Green; return }   # nothing left to fetch
        if (-not $resp.IsSuccessStatusCode) { throw "Download failed ($([int]$resp.StatusCode)): $Url" }
        if ($have -and [int]$resp.StatusCode -ne 206) { $have = 0 }
        if ($total -le 0 -and $resp.Content.Headers.ContentLength) { $total = $have + $resp.Content.Headers.ContentLength }
        $in = $resp.Content.ReadAsStreamAsync().Result
        $fs = New-Object IO.FileStream $Out, $(if ($have) { 'Append' } else { 'Create' }), 'Write'
        try {
            $buf = New-Object byte[] (1MB); [long]$done = $have; $ema = 0.0; $last = @{ t = Get-Date; b = $done }
            $label = Split-Path -Leaf $Out
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) { $fs.Write($buf, 0, $n); $done += $n; Show-Meter $label $done $total ([ref]$ema) ([ref]$last) }
            Show-Meter $label $done $total ([ref]$ema) ([ref]$last) -Force; Write-Host ''
        } finally { $fs.Dispose(); $in.Dispose() }
    } finally { $h.Dispose() }
}
# Chunked copy that feeds one overall meter across many files.
function Copy-Metered($Label, $From, $To, [long]$Total, [ref]$Done, [ref]$Ema, [ref]$Last) {
    $i = [IO.File]::OpenRead($From); $o = [IO.File]::Create($To)
    try {
        $buf = New-Object byte[] (4MB)
        while (($n = $i.Read($buf, 0, $buf.Length)) -gt 0) { $o.Write($buf, 0, $n); $Done.Value += $n; Show-Meter $Label $Done.Value $Total $Ema $Last }
    } finally { $o.Dispose(); $i.Dispose() }
}

# ---- Donkey Kong is a mandatory install step. No ROM, no DonkeyBox. ----
$Rom = if ($Seed -and (Test-Path (Join-Path $Seed 'dkong.zip'))) { Join-Path $Seed 'dkong.zip' } else { $null }
if (-not $Rom) {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'DonkeyBox: pick your Donkey Kong ROM (dkong.zip). This step is mandatory.'
    $dlg.Filter = 'Donkey Kong ROM (dkong.zip)|dkong.zip|ZIP files (*.zip)|*.zip'
    if ($dlg.ShowDialog() -ne 'OK') {
        if ((Read-Host "No dkong.zip yet? Open the guide to getting one in your browser? [Y/n]") -notmatch '^[Nn]') {
            Start-Process 'https://github.com/xegio/donkeybox#getting-a-rom'
        }
        throw 'No ROM, no DonkeyBox. Run the one-liner again once you have dkong.zip.'
    }
    $Rom = $dlg.FileName
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
try { $z = [IO.Compression.ZipFile]::OpenRead($Rom); $n = $z.Entries.Count; $z.Dispose() } catch { $n = 0 }
if ($n -lt 5) { throw "$Rom doesn't look like a Donkey Kong ROM set. No ROM, no DonkeyBox." }

New-Item -ItemType Directory -Force -Path $Work | Out-Null
Set-Location $Work                                   # never sit on the stick we are about to erase
Copy-Item $Rom (Join-Path $Work 'dkong.zip') -Force
$KitDir = Join-Path $Work 'kit'
if (Test-Path $KitDir) { Remove-Item $KitDir -Recurse -Force }
[IO.File]::WriteAllBytes("$Work\kit.zip", [Convert]::FromBase64String($Kit))
Expand-Archive "$Work\kit.zip" $KitDir -Force
$Version  = (Get-Content "$KitDir\VERSION" -ErrorAction SilentlyContinue) -join ''

Say "DonkeyBox $Version - Stage 0 (Windows): build the stick, then reboot into it" Yellow

# ---- 0. Donkey Kong first: MAME for Windows, straight into the cabinet, before the big downloads ----
$MameDir = Join-Path $Work 'mame'
if (-not (Test-Path "$MameDir\mame.exe")) {
    Say 'Fetching MAME for Windows (mamedev.org, via its GitHub releases)'
    $rel = Invoke-RestMethod 'https://api.github.com/repos/mamedev/mame/releases/latest' -Headers @{ 'User-Agent' = 'DonkeyBox' }
    $asset = $rel.assets | Where-Object { $_.name -match '(_x64|_64bit)\.exe$' } | Select-Object -First 1
    if (-not $asset) { throw "No 64-bit Windows MAME in release $($rel.tag_name). No MAME, no DonkeyBox." }
    Get-Download $asset.browser_download_url "$Work\$($asset.name)"
    Say "Unpacking $($asset.name)"
    $p = Start-Process "$Work\$($asset.name)" -ArgumentList "-o`"$MameDir`"", '-y' -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -or -not (Test-Path "$MameDir\mame.exe")) { throw 'MAME did not unpack. No MAME, no DonkeyBox.' }
}
Push-Location $MameDir; $ErrorActionPreference = 'Continue'    # PS 5.1 turns native stderr into errors
$verify = & .\mame.exe -verifyroms dkong -rompath "$Work" 2>&1 | Out-String
$ErrorActionPreference = 'Stop'; Pop-Location
if ($verify -notmatch 'romset dkong .*is good') { Write-Host $verify; throw "$Rom doesn't match this MAME. No working Donkey Kong, no DonkeyBox." }
$env:DONKEYBOX_STATUS = $StatusFile; $env:DONKEYBOX_PANEL = 'yes'
$mameArgs = @('dkong', '-rompath', "`"$Work`"", '-artpath', "`"$KitDir\scripts\mame\artwork`"",
              '-pluginspath', "`"$MameDir\plugins;$KitDir\scripts\mame\plugins`"", '-plugin', 'donkeybox',
              '-view', '"DonkeyBox Cabinet"', '-uifont', 'Consolas', '-window', '-skip_gameinfo')
Start-Process "$MameDir\mame.exe" -ArgumentList $mameArgs -WorkingDirectory $MameDir | Out-Null
$script:PanelStatus = 'Stage 0 (Windows): building the stick'; Say 'Donkey Kong is up. Play while the stick gets built.' Green

# ---- 1. Latest Ubuntu 24.04.x desktop ISO, checked against Canonical's SHA256SUMS ----
$script:PanelStatus = 'Stage 0 (Windows): downloading Ubuntu'; Set-Panel
$sumsText = (New-Object Net.WebClient).DownloadString("$Release/SHA256SUMS")
$sums = $sumsText -split "`n" | Where-Object { $_ -match 'ubuntu-24\.04[.\d]*-desktop-amd64\.iso' } | Select-Object -Last 1
if (-not $sums) { throw "Couldn't find the Ubuntu 24.04 desktop ISO in $Release/SHA256SUMS." }
$sha, $name = ($sums.Trim() -replace '\*', '') -split '\s+', 2
$iso = Join-Path $Work $name.Trim()
Say "Ubuntu: $name"
if ((Test-Path $iso) -and ((Get-Item $iso).Length -gt 1GB)) { Say 'Checking the Ubuntu ISO you already have...' }
if (-not ((Test-Path $iso) -and ((Get-Item $iso).Length -gt 1GB) -and (Get-FileHash $iso -Algorithm SHA256).Hash -eq $sha.ToUpper())) {
    Get-Download "$Release/$($name.Trim())" $iso
}
Say 'Verifying SHA256...'
if ((Get-FileHash $iso -Algorithm SHA256).Hash -ne $sha.ToUpper()) { Remove-Item $iso; throw 'Checksum mismatch: deleted the ISO, run again.' }
Say 'Checksum OK' Green

# ---- 2. Pick the USB stick ----
$usb = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' })
if (-not $usb) { throw 'No USB stick found. Plug one in (16 GB or larger) and run again.' }
$usb | Format-Table Number, FriendlyName, @{n='Size';e={Human $_.Size}} | Out-Host
$default = $usb[0].Number
$num = Ask "Disk number of the stick [$default]"
if (-not $num) { $num = $default }
$disk = Get-Disk -Number $num
if ($disk.BusType -ne 'USB') { throw "Disk $num is not a USB disk. Refusing." }
Write-Host "This ERASES disk $num ($($disk.FriendlyName), $(Human $disk.Size))." -ForegroundColor Red
if ((Ask 'Type ERASE to continue') -cne 'ERASE') { throw 'Stopped. Nothing changed.' }

$script:PanelStatus = 'Stage 0 (Windows): writing the stick'; Set-Panel
# ---- 3. FAT32 stick with the ISO's files (UEFI boots it directly; the stick stays writable) ----
if ($disk.IsOffline) { Set-Disk -Number $num -IsOffline $false }   # test-vm.ps1 leaves the stick offline
if ($disk.IsReadOnly) { Set-Disk -Number $num -IsReadOnly $false }
Clear-Disk -Number $num -RemoveData -RemoveOEM -Confirm:$false
$style = (Get-Disk -Number $num).PartitionStyle   # Clear-Disk leaves some sticks RAW, others still initialized
if ($style -eq 'RAW') { Initialize-Disk -Number $num -PartitionStyle GPT }
elseif ($style -ne 'GPT') { Set-Disk -Number $num -PartitionStyle GPT }
$part = New-Partition -DiskNumber $num -Size 16GB -AssignDriveLetter
Format-Volume -Partition $part -FileSystem FAT32 -NewFileSystemLabel 'DONKEYBOX' -Confirm:$false | Out-Null
$dst = "$($part.DriveLetter):\"

$img = Mount-DiskImage -ImagePath $iso -PassThru
try {
    $src = "$(($img | Get-Volume).DriveLetter):\"
    $files = Get-ChildItem $src -Recurse -File -Force
    $big = $files | Where-Object Length -ge 4GB
    if ($big) { throw "File over 4 GB in the ISO ($($big[0].Name)); FAT32 can't hold it." }
    [long]$total = ($files | Measure-Object Length -Sum).Sum; [long]$done = 0
    $ema = 0; $last = @{ t = Get-Date; b = 0 }
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($src.Length); $to = Join-Path $dst $rel
        $dir = Split-Path $to; if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        Copy-Metered 'Stick' $f.FullName $to $total ([ref]$done) ([ref]$ema) ([ref]$last)
    }
    Write-Host ''
} finally { Dismount-DiskImage -ImagePath $iso | Out-Null }

# ---- 4. The DonkeyBox kit, the ROM, and the two seed files back in the root ----
Say 'Copying the DonkeyBox kit and Donkey Kong to the stick'
robocopy $KitDir "${dst}donkeybox" /E /NFL /NDL /NJH /NJS | Out-Null
New-Item -ItemType Directory -Force -Path "${dst}donkeybox\roms" | Out-Null
Copy-Item "$Work\dkong.zip" "${dst}donkeybox\roms\dkong.zip"
# Extras that sit next to your ROM ride along too (they're yours, never in the repo):
#   ape.txt -> banner art;  phase.wav / done.wav / fail.wav -> sounds
$RomDir = Split-Path -Parent $Rom
if (Test-Path "$RomDir\ape.txt") { New-Item -ItemType Directory -Force -Path "${dst}donkeybox\art" | Out-Null; Copy-Item "$RomDir\ape.txt" "${dst}donkeybox\art\ape.txt"; Say 'Your banner art is on board' Green }
foreach ($w in 'phase','done','fail') {
    if (Test-Path "$RomDir\$w.wav") { New-Item -ItemType Directory -Force -Path "${dst}donkeybox\sounds" | Out-Null; Copy-Item "$RomDir\$w.wav" "${dst}donkeybox\sounds\$w.wav"; Say "Your $w.wav is on board" Green }
}

$script:PanelStatus = 'Stick ready'; Say 'Stick ready. In the live session run:  sudo /cdrom/donkeybox/scripts/donkeybox.sh' Green

# ---- 5. One-time boot into the stick (only if you reboot now; answer N for a VirtualBox practice run) ----
if ((Ask 'Reboot into the stick now? [Y/n]  (N = keep Windows running, e.g. for test-vm.ps1)') -match '^[Nn]') {
    Say 'Not rebooting. Stick is ready.' Green
    return
}
$fw = bcdedit /enum firmware
$entry = $null; $id = $null
foreach ($line in $fw) {
    if ($line -match '^identifier\s+(\{.+\})') { $id = $Matches[1] }
    if ($line -match '^description\s+(.*USB.*)') { $entry = $id; break }
}
if ($entry) {
    bcdedit /set '{fwbootmgr}' bootsequence $entry | Out-Null
    Say "Next boot goes to the stick ($entry)." Green
} else {
    Say 'No USB boot entry found in firmware. At the Lenovo logo press F12 and pick the stick.' Yellow
}
Say 'Turn off Secure Boot only if the stick refuses to start (Ubuntu normally boots with it on).'
Ask 'Press Enter to reboot' | Out-Null
shutdown /r /t 5
