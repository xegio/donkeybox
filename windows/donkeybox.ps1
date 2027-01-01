# DonkeyBox Stage 0: run on the factory Windows of a new laptop. Needs: a USB stick (64 GB+), your dkong.zip,
# and internet for whatever isn't on this PC yet. This one file carries the whole DonkeyBox kit inside it.
#
# One-liner (Administrator PowerShell):
# irm https://raw.githubusercontent.com/xegio/donkeybox/main/dist/donkeybox.ps1 | iex
# Or from a file:   powershell -ExecutionPolicy Bypass -File .\donkeybox.ps1 [options]
#
# The stick ("ready to go"): three partitions.
#   1. DONKEYBOX   FAT32, 8 GB: Ubuntu live + the DonkeyBox kit + a cloud-init seed that starts DonkeyBox by itself
#   2. DBXMACINST  exFAT, 24 GB (-MacInstSizeGB): the macOS FULL installer + install.sh. The Mac VM reads this partition
#                  straight from the stick, read-only: no 17 GB copy inside Ubuntu, and nothing else of the stick
#                  (msdm.bin, your answer file) is visible to the Mac.
#   3. DBXPAYLOAD  exFAT, the rest: every download the install needs (Ubuntu, Windows, macOS full installer, VirtIO,
#                  apt packages for Ubuntu/QEMU/OVMF/swtpm/Claude, Claude for Windows/macOS, MAME, ROM) + SHA256SUMS.
#                  The laptop install then runs with no network at all, and checks every file before it wipes anything.
# Options:
#   -LiveOnly        rebuild only partition 1 from the payload's Ubuntu ISO + the kit. Partition 2 is not touched, and
#                    nothing is downloaded.
#   -Refresh         partition 2: fetch only what changed upstream or is missing, then rewrite SHA256SUMS.
#   -NoFetch         never download: build from local copies only, and list what is missing (name, source, size)
#   -From DIR        extra folders with local copies (ISOs, installers); %LOCALAPPDATA%\DonkeyBox and Downloads are
#                    always searched
#   -TargetDisk N    the stick by disk number (no question)
#   -TargetImage F   build onto a virtual disk file instead (.vhd, made if missing, -ImageSizeGB): practice runs
#   -Yes             no questions (still refuses a non-USB disk unless it is -TargetImage)
#   -NoLocal         don't reuse copies already on this PC (only -From folders): everything is downloaded fresh
#   -NoVerify        don't read the stick back after writing the payload (it is, by default)
#   -NoMenu          skip the setup menu (what goes on the laptop): the live session shows its own instead
#   -NoReboot -NoGame -AI -KitDir DIR -Rom FILE -Log FILE
# msdm.bin (the firmware's Windows key table) survives every rebuild: kept from the stick, else restored from
# %LOCALAPPDATA%\DonkeyBox\test\msdm.bin, then checked by SHA256 (only MATCH / MISMATCH is shown, never its contents).
#
# STATUS: 0.4.0-alpha, UNTESTED on the real laptop. Build with tools/bundle.sh; dist/donkeybox.ps1 is the one to use.
param(
    [switch]$LiveOnly, [switch]$Refresh, [switch]$NoFetch, [string[]]$From = @(),
    [switch]$NoDrivers, [int]$TargetDisk = -1, [string]$TargetImage = '', [int]$ImageSizeGB = 240, [int]$LiveSizeGB = 8, [int]$MacInstSizeGB = 24,
    [switch]$Yes, [switch]$NoReboot, [switch]$NoGame, [switch]$AI, [switch]$NoLocal, [switch]$NoMenu,
    [string]$KitDir = '', [string]$Rom = '', [string]$Log = '', [switch]$NoVerify
)
$ErrorActionPreference = 'Stop'
trap {   # say exactly where it broke, so a photo of the error is enough to fix it
    Write-Host ("DonkeyBox stopped at script line {0}: {1}" -f $_.InvocationInfo.ScriptLineNumber, "$($_.InvocationInfo.Line)".Trim()) -ForegroundColor Red
    Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red
    if ($script:Attached) { try { Dismount-DiskImage -ImagePath $script:Attached | Out-Null } catch { } }
    try { Stop-DbxGame } catch { }
    if ($Log) { try { Stop-Transcript | Out-Null } catch { } }
    break
}
$Seed     = $PSScriptRoot                          # empty when run through irm | iex
$Work     = Join-Path $env:LOCALAPPDATA 'DonkeyBox'   # laptop SSD: downloads + a safe copy of the ROM
$Release  = 'https://releases.ubuntu.com/24.04'
$Kit      = '@@DONKEYBOX_KIT@@'                       # base64 zip of the repo, filled in by tools/bundle.sh
$PyEmbed  = 'https://www.python.org/ftp/python/3.12.8/python-3.12.8-embed-amd64.zip'
# Pinned downloads with their SHA256 (review M6). Python's is python.org's own (the file's .spdx.json). MAME's was taken
# from the release file, whose SHA-1 matches the one SourceForge publishes. Newer MAME: change URL and hash together.
$PyEmbedSha256 = '8d3f33be9eb810f23c102f08475af2854e50484b8e4e06275e937be61ce3d2fb'
$MameUrl       = 'https://github.com/mamedev/mame/releases/download/mame0289/mame0289b_x64.exe'
$MameSha256    = 'a1aa7912168c9d1b05e611906bc21b8b9be3935822aead36d12a1da363150b7d'
# WebView2 SDK for the window: one NuGet release, the hash checked against NuGet's own SHA512 when it was pinned.
$WebView2Ver    = '1.0.4402.50'
$WebView2Sha256 = 'ce932a5fc2e49a050839434eec3d31f8ff0b7cb8e2ffcc79cb541b256f4b1f2b'
$TestMsdm = Join-Path $Work 'test\msdm.bin'
$script:Attached = $null; $script:Missing = New-Object System.Collections.Generic.List[string]

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this from PowerShell opened as Administrator.'
}
if ($LiveOnly -and $Refresh) { throw '-LiveOnly and -Refresh are separate jobs: run one, then the other.' }
if ($Log) { Start-Transcript -Path $Log -Append | Out-Null }
New-Item -ItemType Directory -Force -Path $Work | Out-Null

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
# Resumable download with a live meter. With -Sha256 the file must match it, or it is deleted and the run stops.
function Get-Download($Url, $Out, [string]$Sha256) {
    Get-DownloadOnce $Url $Out
    if ($Sha256) {
        $got = (Get-FileHash -Algorithm SHA256 $Out).Hash
        if ($got -ne $Sha256) { Remove-Item $Out -Force; throw "$(Split-Path -Leaf $Out): SHA256 MISMATCH with the pinned file (deleted). Run DonkeyBox again to download it again." }
        Say "$(Split-Path -Leaf $Out): SHA256 MATCH" Green
    }
}
function Get-DownloadOnce($Url, $Out) {
    if ($NoFetch) { throw "Would download $Url but -NoFetch is set." }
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
        # A dropped connection ends the stream like a finished file: a cut-off MAME installer then waits behind a hidden error box forever
        if ($total -gt 0 -and $done -ne $total) { throw "Download of $label stopped early ($(Human $done) of $(Human $total)). Run DonkeyBox again: it picks up where it stopped." }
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
function Sha([string]$f) { (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash }

# ---- The kit: -KitDir, a repo checkout this script sits in, or the copy bundled inside this file ----
if (-not $KitDir -and $Seed -and (Test-Path (Join-Path $Seed '..\scripts\donkeybox.sh'))) { $KitDir = (Resolve-Path (Join-Path $Seed '..')).Path }
if (-not $KitDir) {
    if ($Kit.StartsWith('@@')) { throw 'This is the unbundled template. Use dist/donkeybox.ps1 (built by tools/bundle.sh), or pass -KitDir.' }
    $KitDir = Join-Path $Work 'kit'
    if (Test-Path $KitDir) { Remove-Item $KitDir -Recurse -Force }
    [IO.File]::WriteAllBytes("$Work\kit.zip", [Convert]::FromBase64String($Kit))
    Expand-Archive "$Work\kit.zip" $KitDir -Force
}
$Version = (Get-Content "$KitDir\VERSION" -ErrorAction SilentlyContinue) -join ''

# ---- Donkey Kong is a mandatory install step. No ROM, no DonkeyBox. ----
if (-not $Rom) { $Rom = if ($Seed -and (Test-Path (Join-Path $Seed 'dkong.zip'))) { Join-Path $Seed 'dkong.zip' } elseif (Test-Path "$Work\dkong.zip") { "$Work\dkong.zip" } else { '' } }
if (-not $Rom) {
    if ($Yes) { throw 'No dkong.zip (-Rom FILE). No ROM, no DonkeyBox.' }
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
Set-Location $Work                                   # never sit on the stick we are about to erase
if ((Resolve-Path $Rom).Path -ne (Join-Path $Work 'dkong.zip')) { Copy-Item $Rom (Join-Path $Work 'dkong.zip') -Force }

$job = if ($LiveOnly) { 'rebuild the live partition' } elseif ($Refresh) { 'refresh the payload' } else { 'build the ready-to-go stick' }
Say "DonkeyBox $Version - Stage 0 (Windows): $job" Yellow

# ---- The all-in-one window: Donkey Kong + a web page for the files only a web page can give ----
$Ui = Join-Path $Work 'ui'; $script:WindowUp = $false
function Get-WebView2 {   # Microsoft's WebView2 SDK (NuGet): the browser engine itself is part of Windows 11
    $dir = Join-Path $Work 'webview2'
    if (Test-Path "$dir\Microsoft.Web.WebView2.WinForms.dll") { return $dir }
    if ($NoFetch) { return $null }
    $v = $WebView2Ver; $pkg = "$Work\webview2-$v.nupkg"
    Get-Download "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$v/microsoft.web.webview2.$v.nupkg" $pkg $WebView2Sha256
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $z = [IO.Compression.ZipFile]::OpenRead($pkg)
    try {
        foreach ($want in 'Microsoft.Web.WebView2.Core.dll', 'Microsoft.Web.WebView2.WinForms.dll', 'WebView2Loader.dll') {
            $e = $z.Entries | Where-Object { $_.Name -eq $want -and ($_.FullName -match '^lib/net4' -or $_.FullName -match '^runtimes/win-x64/native/') } |
                 Sort-Object FullName | Select-Object -Last 1
            if (-not $e) { throw "$want is not in the WebView2 package $v" }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($e, (Join-Path $dir $want), $true)
        }
    } finally { $z.Dispose() }
    Say "Web view parts ready (WebView2 SDK $v)" Green
    return $dir
}
# The game and the DonkeyBox window close themselves when the build ends, passed or failed (Beast, Jan 1: three leftover
# Donkey Kong windows on Gamma after practice builds). Nice first (MAME saves its settings), then for sure.
function Stop-DbxGame {
    $ids = @()
    if ($script:MameProc) { $ids += $script:MameProc.Id }
    $act = Join-Path $Ui 'active'
    if (Test-Path $act) { $w = "$(Get-Content $act -ErrorAction SilentlyContinue)".Trim(); if ($w -match '^\d+$') { $ids += [int]$w } }
    foreach ($id in $ids) {
        $p = Get-Process -Id $id -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        try { [void]$p.CloseMainWindow() } catch { }
        if (-not $p.WaitForExit(5000)) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
    }
    Remove-Item $act -Force -ErrorAction SilentlyContinue
    $script:MameProc = $null
}
function Start-DbxWindow([int]$MamePid) {
    try { $wv = Get-WebView2 } catch { $wv = $null; Say "No web view ($($_.Exception.Message)): pages open in your browser instead." Yellow }
    if (-not $wv) { return }
    Remove-Item "$Ui\*" -Force -ErrorAction SilentlyContinue
    Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File',
        "`"$KitDir\windows\donkeybox-window.ps1`"", '-Work', "`"$Work`"", '-MamePid', $MamePid, '-WebView2', "`"$wv`"" | Out-Null
    for ($i = 0; $i -lt 40 -and -not (Test-Path "$Ui\active"); $i++) { Start-Sleep -Milliseconds 250 }
    $script:WindowUp = Test-Path "$Ui\active"
    if ($script:WindowUp) { Say 'DonkeyBox window up: Donkey Kong, and web pages when a download needs one' Green }
    else { Say "The DonkeyBox window didn't start (see $Ui\window.log): pages open in your browser instead." Yellow }
}
# Ask the window for a page; the download it catches is saved in $Dir. Returns the request id ($null: no window).
function Request-Web($Title, $Url, $Dir, $Match, $Auto = '') {   # $Auto: an autopilot the window knows (donkeybox-window.ps1)
    if (-not $script:WindowUp) { Say "$Title`: opening $Url in your browser. Save the file in Downloads, then run this again." Yellow; Start-Process $Url; return $null }
    $id = [guid]::NewGuid().ToString('n').Substring(0, 8)
    $rf = "$Ui\web-request-$((Get-Date).ToString('yyyyMMddHHmmssfff'))-$id.json"   # the window shows them oldest first
    @{ id = $id; title = $Title; url = $Url; dir = $Dir; match = $Match; auto = $Auto } | ConvertTo-Json | Set-Content "$rf.tmp" -Encoding utf8
    Move-Item "$rf.tmp" $rf -Force
    Say "$Title (in the DonkeyBox window; the build carries on)" Yellow
    return $id
}
function Wait-Web($Id, $Title) {   # until the window has the whole file; the girder meter follows the download
    $ema = 0.0; $last = @{ t = Get-Date; b = 0 }; $said = $false
    while ($true) {
        $s = try { Get-Content "$Ui\web-state-$Id.json" -Raw -ErrorAction Stop | ConvertFrom-Json } catch { $null }
        if ($s -and $s.id -eq $Id) {
            if ($s.state -eq 'done') { Write-Host ''; Say "$Title`: $(Split-Path -Leaf $s.file) ($(Human $s.done))" Green; return $s.file }
            if ($s.state -eq 'downloading' -and $s.total -gt 0) { Show-Meter $Title ([long]$s.done) ([long]$s.total) ([ref]$ema) ([ref]$last) }
            elseif (-not $said) { Say "Waiting for you in the DonkeyBox window: $Title" Yellow; $said = $true }
        }
        if (-not (Test-Path "$Ui\active")) { throw "The DonkeyBox window was closed before $Title finished. Run this again (it picks up where it left off)." }
        Start-Sleep -Milliseconds 500
    }
}
function Find-WinIso {   # any .iso over 4 GB with a Windows x64 volume label (CCCOMA_X64FRE_...), whatever its name; same test as payload.py
    foreach ($d in $script:LocalDirs) {
        foreach ($f in (Get-ChildItem $d -Recurse -Depth 2 -File -Filter *.iso -ErrorAction SilentlyContinue | Where-Object Length -ge 4GB | Sort-Object LastWriteTime -Descending)) {
            try { $s = [IO.File]::OpenRead($f.FullName); $b = New-Object byte[] 32; [void]$s.Seek(0x8028, 0); [void]$s.Read($b, 0, 32); $s.Close() } catch { continue }
            if ([Text.Encoding]::ASCII.GetString($b) -match 'X64FRE') { return $f.FullName }
        }
    }
    return $null
}
function Find-Local($Pattern, [long]$MinSize = 0) {   # the copies payload.py would reuse (same folders, 3 levels deep)
    foreach ($d in $script:LocalDirs) {
        $f = Get-ChildItem $d -Recurse -Depth 2 -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match "^$Pattern$" -and $_.Length -ge $MinSize } |
             Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($f) { return $f.FullName }
    }
    return $null
}

# ---- 0. Donkey Kong first: MAME for Windows, straight into the cabinet ----
if (-not $NoGame) {
    $MameDir = Join-Path $Work 'mame'
    if (-not (Test-Path "$MameDir\mame.exe")) {
        Say 'Fetching MAME for Windows (mamedev.org, via its GitHub releases)'
        $sfx = Join-Path $Work (Split-Path -Leaf $MameUrl)
        Get-Download $MameUrl $sfx $MameSha256
        Say "Unpacking $(Split-Path -Leaf $sfx)"
        $p = Start-Process $sfx -ArgumentList "-o`"$MameDir`"", '-y' -Wait -PassThru -WindowStyle Hidden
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
    $mame = Start-Process "$MameDir\mame.exe" -ArgumentList $mameArgs -WorkingDirectory $MameDir -PassThru; $script:MameProc = $mame
    $script:PanelStatus = "Stage 0 (Windows): $job"; Say 'Donkey Kong is up. Play while the stick gets built.' Green
    Start-DbxWindow $mame.Id
}

# ---- Python for the payload builder: one already here, else the official embeddable zip ----
function Find-Python {
    foreach ($c in 'python', 'py', 'python3') {
        foreach ($g in @(Get-Command $c -All -ErrorAction SilentlyContinue)) {
            if ($g.Source -like '*\WindowsApps\*') { continue }   # Store stubs, not Python
            try { $v = & $g.Source -c 'import sys,ssl,lzma,bz2;print(sys.version_info[0]*100+sys.version_info[1])' 2>$null; if ([int]$v -ge 308) { return $g.Source } } catch { }
        }
    }
    $emb = Join-Path $Work 'python\python.exe'
    if (Test-Path $emb) { return $emb }
    if ($NoFetch) { $script:Missing.Add("MISSING python (payload builder) | $PyEmbed | ~11 MB"); return $null }
    Get-Download $PyEmbed "$Work\python-embed.zip" $PyEmbedSha256; Expand-Archive "$Work\python-embed.zip" (Join-Path $Work 'python') -Force
    return $emb
}
function Invoke-Payload([string[]]$PArgs) {   # payload.py with its PROGRESS lines turned into the girder meter
    $psi = New-Object Diagnostics.ProcessStartInfo $script:Py
    # Quoted for Windows' argument rules: a trailing backslash ("E:\", a stick's root) must be doubled, or it escapes the
    # closing quote and glues the next arguments onto this one (run 23: -From G:\ was silently ignored, all downloaded).
    $psi.Arguments = (@('-I', '-u', "`"$KitDir\tools\payload.py`"") + ($PArgs | ForEach-Object { '"' + ($_ -replace '(\\+)$', '$1$1') + '"' })) -join ' '
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi); $err = $p.StandardError.ReadToEndAsync()
    $lbl = ''; $ema = 0.0; $last = @{ t = Get-Date; b = 0 }
    while ($null -ne ($l = $p.StandardOutput.ReadLine())) {
        if ($l -match '^PROGRESS (\d+) (\d+) (\d+) (.*)$') {
            if ($Matches[4] -ne $lbl) { if ($lbl) { Write-Host '' }; $lbl = $Matches[4]; $ema = 0.0; $last = @{ t = Get-Date; b = [long]$Matches[2] } }
            Show-Meter $lbl ([long]$Matches[2]) ([long]$Matches[3]) ([ref]$ema) ([ref]$last)
        } else {
            if ($lbl) { Write-Host ''; $lbl = '' }
            $c = switch -regex ($l) { '^OK' { 'Green' } '^(WARN|MISSING)' { 'Yellow' } '^FAIL' { 'Red' } default { 'Cyan' } }
            Say $l $c; if ($l -match '^MISSING') { $script:Missing.Add($l) }
        }
    }
    if ($lbl) { Write-Host '' }
    $p.WaitForExit(); $e = $err.Result
    if ($e.Trim()) { $e.Trim() -split "`n" | Select-Object -Last 12 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkYellow } }
    return $p.ExitCode
}

# ---- The target: a USB stick, or a virtual disk file for practice runs ----
# The default stick: a USB disk that already is a DonkeyBox stick, or the only USB disk there is. With more than one
# and none labelled DONKEYBOX there is no default: a USB backup drive is a USB disk too (review M3).
function Get-StickDefault($usb) {
    foreach ($u in @($usb)) {
        $labels = @(Get-Partition -DiskNumber $u.Number -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue | ForEach-Object { $_.FileSystemLabel })
        if ($labels -contains 'DONKEYBOX') { return $u.Number }
    }
    if (@($usb).Count -eq 1) { return @($usb)[0].Number }
    return $null
}
if ($TargetImage) {
    if ($TargetImage -notmatch '\.vhdx?$') { throw '-TargetImage must end in .vhd (VirtualBox writes VHD; it only reads VHDX).' }
    $TargetImage = [IO.Path]::GetFullPath($TargetImage)
    if (-not (Test-Path $TargetImage)) {
        if ($LiveOnly -or $Refresh) { throw "$TargetImage doesn't exist: build it first (no -LiveOnly / -Refresh)." }
        New-Item -ItemType Directory -Force -Path (Split-Path $TargetImage) | Out-Null
        Say "Creating $TargetImage ($ImageSizeGB GB, grows as it fills)"
        "create vdisk file=`"$TargetImage`" maximum=$($ImageSizeGB * 1024) type=expandable" | diskpart | Out-Null
        if (-not (Test-Path $TargetImage)) { throw "diskpart couldn't create $TargetImage" }
    }
    $di = Get-DiskImage -ImagePath $TargetImage
    if (-not $di.Attached) { $di = Mount-DiskImage -ImagePath $TargetImage -NoDriveLetter -PassThru }
    $script:Attached = $TargetImage
    $num = ($di | Get-Disk).Number
} else {
    if ($TargetDisk -ge 0) { $num = $TargetDisk } else {
        $usb = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' })
        if (-not $usb) { throw 'No USB stick found. Plug one in (64 GB or larger) and run again.' }
        $usb | Format-Table Number, FriendlyName, @{n='Size';e={Human $_.Size}} | Out-Host
        $default = Get-StickDefault $usb
        $num = Ask "Disk number of the stick [$(if ($null -ne $default) { $default } else { 'type it' })]"
        if (-not $num) {
            if ($null -eq $default) { throw 'More than one USB disk and none is a DonkeyBox stick: type its disk number (or use -TargetDisk). Nothing changed.' }
            $num = $default
        }
    }
    if ((Get-Disk -Number $num).BusType -ne 'USB') { throw "Disk $num is not a USB disk. Refusing." }
}
$disk = Get-Disk -Number $num
if ($disk.IsOffline) { Set-Disk -Number $num -IsOffline $false }   # test-vm.ps1 leaves the stick offline
if ($disk.IsReadOnly) { Set-Disk -Number $num -IsReadOnly $false }
function Find-Part($label) {
    foreach ($p in @(Get-Partition -DiskNumber $num -ErrorAction SilentlyContinue)) {
        $v = $p | Get-Volume -ErrorAction SilentlyContinue
        if ($v -and $v.FileSystemLabel -eq $label) {
            if (-not $p.DriveLetter -or $p.DriveLetter -eq [char]0) { $p | Add-PartitionAccessPath -AssignDriveLetter; $p = Get-Partition -DiskNumber $num -PartitionNumber $p.PartitionNumber }
            return $p
        }
    }
    return $null
}

# ---- msdm.bin + the stick's own settings survive every rebuild ----
# The kept copy lives on this PC in a dated folder that is never deleted: a rebuild that stopped after clearing the
# stick used to delete the only kept msdm.bin on the next try (review H1). With none on the stick, the newest kept one is used.
$KeepRoot = Join-Path $Work 'stick-keep'
$Keep = Join-Path $KeepRoot (Get-Date -Format 'yyyyMMdd-HHmmss')
# A conf written by test-vm.ps1 (TEST_MODE, a test password, small VMs) and its SSH key are for practice runs only: not
# carried into a rebuilt stick (review H3). test-vm.ps1 writes them again for the next practice run.
function Test-DbxTestConf([string]$Path) {
    $t = [IO.File]::ReadAllText((Convert-Path -LiteralPath $Path))   # Convert-Path: a full file path for .NET (also on Linux pwsh in tests)
    # Any TEST_ setting counts (TEST_MODE, TEST_GUESTS=fake for the stand-in guests, TEST_PASSWORD...), not just TEST_MODE=yes.
    return ($t -match 'Written by test-vm\.ps1') -or ($t -match '(?m)^[ \t]*(export[ \t]+)?TEST_[A-Z_]*=')
}
# A real stick never carries practice settings: checked on the finished stick, just before "Stick ready" (Beast, Dec 31:
# no stand-in guests on the real install). A stray SSH test key is removed; a conf with TEST_ lines stops the build.
# test-vm.ps1 writes its practice settings onto the stick AFTER this build, so it is never in the way of a practice run.
function Assert-DbxRealStick([string]$Root) {
    if (Test-Path "${Root}donkeybox-test.pub") { Remove-Item "${Root}donkeybox-test.pub" -Force; Say 'Removed donkeybox-test.pub from the stick (practice runs only)' Yellow }
    $bad = @()
    foreach ($rel in 'donkeybox.conf', 'donkeybox\donkeybox.conf') {
        if ((Test-Path "$Root$rel") -and (Test-DbxTestConf "$Root$rel")) { $bad += $rel }
    }
    if ($bad.Count) { throw "Practice-run settings (TEST_ lines: test mode, stand-in guests, test password) are on the stick in: $($bad -join ', '). A real stick must not have them. Remove those lines and build again." }
}
function Save-Keepers {
    if ((Test-Path $KeepRoot) -and -not (Test-Path $KeepRoot -PathType Container)) { Remove-Item $KeepRoot -Force }
    if ((Test-Path $KeepRoot) -and (Get-ChildItem $KeepRoot -File -ErrorAction SilentlyContinue)) {   # an older flat stick-keep: move it into a dated folder
        $old = Join-Path $KeepRoot 'older'; New-Item -ItemType Directory -Force $old | Out-Null
        Get-ChildItem $KeepRoot -File | Move-Item -Destination $old -Force
        if (Test-Path "$KeepRoot\private") { Move-Item "$KeepRoot\private" "$old\private" -Force }
    }
    New-Item -ItemType Directory -Force -Path $Keep | Out-Null
    foreach ($lab in 'DONKEYBOX', 'DBXPAYLOAD') {
        $p = Find-Part $lab; if (-not $p) { continue }
        $r = "$($p.DriveLetter):\"
        foreach ($rel in 'donkeybox\private', 'private') { if (Test-Path "$r$rel\msdm.bin") { New-Item -ItemType Directory -Force "$Keep\private" | Out-Null; if (-not (Test-Path "$Keep\private\msdm.bin")) { Copy-Item "$r$rel\*" "$Keep\private\" -Recurse -Force } } }
        if ($lab -eq 'DONKEYBOX' -and (Test-Path "${r}donkeybox.conf") -and (Test-DbxTestConf "${r}donkeybox.conf")) {
            Say 'Left out the practice-run settings (donkeybox.conf written by test-vm.ps1, and donkeybox-test.pub): not for a real install' Yellow
        } else {
            foreach ($f in 'donkeybox.conf', 'donkeybox-test.pub') { if ((Test-Path "$r$f") -and $lab -eq 'DONKEYBOX') { Copy-Item "$r$f" "$Keep\$f" -Force } }
        }
    }
    if (-not (Test-Path "$Keep\private\msdm.bin")) {   # none on the stick (an earlier rebuild stopped halfway): the newest kept copy
        $prev = Get-ChildItem $KeepRoot -Recurse -Filter msdm.bin -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike "$Keep\*" } | Sort-Object LastWriteTime | Select-Object -Last 1
        if ($prev) { New-Item -ItemType Directory -Force "$Keep\private" | Out-Null; Copy-Item $prev.FullName "$Keep\private\msdm.bin" -Force; Say "The stick had no msdm.bin: using the copy kept at $($prev.DirectoryName)" Yellow }
    }
    $k = @(Get-ChildItem $Keep -Recurse -File).Count
    if ($k) { Say "Kept $k file(s) from the stick (msdm.bin, settings) for after the rebuild" Green }
}
# ---- this laptop's own Windows drivers, for the Windows VM (gap list items 8 and 10) ----
# The stick is built on the laptop's factory Windows, which has every driver for its hardware already: Wi-Fi (MediaTek
# MT7925: maybe not in Windows' own set, and with the card handed over there is no other network to fetch it with),
# Bluetooth, Radeon, fingerprint reader, cameras, AMD audio (speakers, microphones). pnputil exports them (third-party
# drivers only, oemN.inf) to DBXPAYLOAD\private\windows-drivers; the Windows VM installs them in its setup step. Not
# secret, but Lenovo's/AMD's files: on the stick only, never in the repo. -NoDrivers skips it.
function Export-LaptopDrivers($P2) {
    if ($NoDrivers -or -not $P2) { return }
    $dst = "$P2\private\windows-drivers"
    $classes = 'NET', 'BLUETOOTH', 'DISPLAY', 'BIOMETRIC', 'CAMERA', 'IMAGE', 'MEDIA', 'HIDCLASS', 'SYSTEM', 'EXTENSION', 'SOFTWARECOMPONENT'
    $infs = @(Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue |
        Where-Object { $_.InfName -like 'oem*.inf' -and $classes -contains "$($_.DeviceClass)".ToUpper() } |
        Select-Object -ExpandProperty InfName -Unique)
    if (-not $infs.Count) { Say 'No drivers of this laptop to export (not its factory Windows?): the Windows VM gets Windows Update''s' Yellow; return }
    Remove-Item $dst -Recurse -Force -ErrorAction SilentlyContinue; New-Item -ItemType Directory -Force $dst | Out-Null
    $n = 0
    foreach ($inf in $infs) {
        $n++; Set-Panel 'Exporting this laptop''s drivers' ([int](100 * $n / $infs.Count)) "$inf ($n of $($infs.Count))"
        & pnputil.exe /export-driver $inf "$dst\$($inf -replace '\.inf$','')" 2>&1 | Out-Null
    }
    $size = (Get-ChildItem $dst -Recurse -File | Measure-Object Length -Sum).Sum
    Say "This laptop's drivers for the Windows VM: $($infs.Count) exported ($(Human $size)), Wi-Fi, Radeon, fingerprint, audio among them" Green
}
function Restore-Msdm($P1, $P2) {
    $src = if (Test-Path "$Keep\private\msdm.bin") { "$Keep\private\msdm.bin" } elseif (Test-Path $TestMsdm) { $TestMsdm } else { $null }
    if (-not $src) { Say 'No msdm.bin to put back (the live session saves the firmware''s copy on first boot).' Yellow; return }
    New-Item -ItemType Directory -Force "$P1\donkeybox\private" | Out-Null
    Copy-Item "$Keep\private\*" "$P1\donkeybox\private\" -Recurse -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path "$P1\donkeybox\private\msdm.bin")) { Copy-Item $src "$P1\donkeybox\private\msdm.bin" -Force }
    if ($P2) { New-Item -ItemType Directory -Force "$P2\private" | Out-Null; Copy-Item "$P1\donkeybox\private\msdm.bin" "$P2\private\msdm.bin" -Force }
    $ref = $src   # what was put back: the kept copy first (this PC's practice copy only when there is none; review L6)
    $res = if ((Sha "$P1\donkeybox\private\msdm.bin") -eq (Sha $ref)) { 'MATCH' } else { 'MISMATCH' }
    if ($P2 -and (Sha "$P2\private\msdm.bin") -ne (Sha $ref)) { $res = 'MISMATCH' }
    Say "msdm.bin on the stick vs $(if ($ref -eq $TestMsdm) { '%LOCALAPPDATA%\DonkeyBox\test' } else { 'the kept copy' }): SHA256 $res" $(if ($res -eq 'MATCH') { 'Green' } else { 'Red' })
    if ($res -ne 'MATCH') { throw 'msdm.bin MISMATCH after the rebuild. Stopped.' }
}

# ---- The setup menu: what goes on this laptop (windows/setup-menu.ps1; the live session then skips its own) ----
# Only for a full build, before anything is erased: Q in the menu stops with nothing changed.
$script:Choice = $null; $script:MenuBlock = $null
. "$KitDir\windows\setup-menu.ps1"   # always: the payload step needs Get-DbxPayloadItems for -Refresh too
if (-not ($LiveOnly -or $Refresh)) {
    $oldConf = ''; $pc = Find-Part 'DONKEYBOX'
    if ($pc -and (Test-Path "$($pc.DriveLetter):\donkeybox.conf")) { $oldConf = [IO.File]::ReadAllText("$($pc.DriveLetter):\donkeybox.conf") }
    $why = Get-DbxMenuSkip -Yes:$Yes -NoMenu:$NoMenu -StickConf $oldConf
    if (-not $why) {
        $prev = $script:PanelStatus; $script:PanelStatus = '>>> WAITING FOR YOU IN THE TERMINAL <<<'; Set-Panel   # pauses the game
        try { $script:Choice = Show-DbxSetupMenu (Get-DbxMenuDefaults ([IO.File]::ReadAllText("$KitDir\donkeybox.conf")) $oldConf) }
        finally { $script:PanelStatus = $prev; Set-Panel }
        if (-not $script:Choice) { $why = 'no console to show it in' }
    }
    if ($script:Choice) { $script:MenuBlock = Format-DbxMenuBlock $script:Choice; Say (Get-DbxMenuSummary $script:Choice) Green }
    else { Say "Setup menu skipped ($why): the live session shows it, or uses donkeybox.conf as is" }
}
$noWin = $script:Choice -and $script:Choice['ENABLE_WINDOWS'] -eq 'no'
$noMac = $script:Choice -and $script:Choice['ENABLE_MACOS'] -eq 'no'

# ---- What is about to happen ----
$what = if ($LiveOnly) { "rebuilds ONLY the live partition (DONKEYBOX) on disk $num; the payload partition is not touched" }
        elseif ($Refresh) { "refreshes the payload partition (DBXPAYLOAD) on disk $num; the live partition is not touched" }
        else { "ERASES disk $num and makes the three partitions (live, macOS installer, payload)" }
Write-Host "This $what ($($disk.FriendlyName), $(Human $disk.Size))." -ForegroundColor Red
if (-not $Yes -and -not $Refresh) { if ((Ask 'Type ERASE to continue') -cne 'ERASE') { throw 'Stopped. Nothing changed.' } }
$script:Py = Find-Python
$WebDl = Join-Path $Work 'web-downloads'   # what the DonkeyBox window downloads (Windows ISO, answer file)
$local = if ($NoLocal) { @($WebDl) } else { @($Work, (Join-Path $Work 'macos'), (Join-Path $env:USERPROFILE 'Downloads')) }
$script:LocalDirs = @(); $fromArgs = @()
# @(): "if" hands back one folder as a plain string, and string + array would glue the paths together
foreach ($d in @($local) + @($From)) { if ($d -and (Test-Path $d)) { $script:LocalDirs += $d; $fromArgs += '--from', $d } }
if ($NoLocal) { Say 'Reusing no copies from this PC (-NoLocal): everything is downloaded fresh' Yellow }

# ---- 1. The partitions ----
$script:PanelStatus = "Stage 0 (Windows): $job"; Set-Panel
if ($LiveOnly -or $Refresh) {
    $p1 = Find-Part 'DONKEYBOX'; $p2 = Find-Part 'DBXPAYLOAD'; $p3 = Find-Part 'DBXMACINST'   # older sticks: no DBXMACINST (installer stays in the payload)
    if (-not $p2) { throw "No DBXPAYLOAD partition on disk ${num}: build the stick first (no -LiveOnly / -Refresh)." }
    if ($LiveOnly -and -not $p1) { throw "No DONKEYBOX partition on disk ${num}." }
    $P2 = "$($p2.DriveLetter):"
    if ($LiveOnly) { Save-Keepers; Format-Volume -Partition $p1 -FileSystem FAT32 -NewFileSystemLabel 'DONKEYBOX' -Confirm:$false | Out-Null; $p1 = Find-Part 'DONKEYBOX' }
} else {
    if ($disk.Size -lt 60GB) { Say "This disk is $(Human $disk.Size): it wants about 60 GB: 8 GB live + $MacInstSizeGB GB macOS installer + about 28 GB payload." Yellow }
    Save-Keepers
    if ((Get-Disk -Number $num).PartitionStyle -ne 'RAW') { Clear-Disk -Number $num -RemoveData -RemoveOEM -Confirm:$false }   # a new image is RAW: nothing to clear
    $style = (Get-Disk -Number $num).PartitionStyle   # Clear-Disk leaves some sticks RAW, others still initialized
    if ($style -eq 'RAW') { Initialize-Disk -Number $num -PartitionStyle GPT }
    elseif ($style -ne 'GPT') { Set-Disk -Number $num -PartitionStyle GPT }
    $p1 = New-Partition -DiskNumber $num -Size ([long]$LiveSizeGB * 1GB) -AssignDriveLetter
    Format-Volume -Partition $p1 -FileSystem FAT32 -NewFileSystemLabel 'DONKEYBOX' -Confirm:$false | Out-Null
    $p3 = New-Partition -DiskNumber $num -Size ([long]$MacInstSizeGB * 1GB) -AssignDriveLetter
    Format-Volume -Partition $p3 -FileSystem exFAT -NewFileSystemLabel 'DBXMACINST' -Confirm:$false | Out-Null
    $p2 = New-Partition -DiskNumber $num -UseMaximumSize -AssignDriveLetter
    Format-Volume -Partition $p2 -FileSystem exFAT -NewFileSystemLabel 'DBXPAYLOAD' -Confirm:$false | Out-Null
    $p1 = Find-Part 'DONKEYBOX'; $p2 = Find-Part 'DBXPAYLOAD'; $p3 = Find-Part 'DBXMACINST'; $P2 = "$($p2.DriveLetter):"
    Say "Partitions: DONKEYBOX $(Human ([long]$LiveSizeGB * 1GB)) FAT32 + DBXMACINST $(Human $p3.Size) exFAT + DBXPAYLOAD $(Human $p2.Size) exFAT" Green
}
$P1 = if ($p1) { "$($p1.DriveLetter):" } else { $null }
$P3 = if ($p3) { "$($p3.DriveLetter):" } else { $null }

# ---- 2. The payload (not for -LiveOnly: that never touches partition 2) ----
if (-not $LiveOnly) {
    if (-not $script:Py) { throw 'No Python for the payload builder (see MISSING above).' }
    $cmd = if ($Refresh) { 'refresh' } else { 'build' }
    # Files only a web page gives: the Windows 11 ISO (Microsoft's links expire) and your answer file. The window shows
    # the page now, and the rest of the payload downloads while you click through it.
    $webWait = @()
    if (-not $NoFetch -and -not $noWin) {   # both pages are for the Windows VM
        New-Item -ItemType Directory -Force -Path $WebDl | Out-Null
        $haveIso = (Find-WinIso) -or (Get-ChildItem "$P2\windows\*.iso" -ErrorAction SilentlyContinue)
        # The answer files payload.py would take: a practice one (.e2e.xml) only for a practice image, and none with a
        # product key (the live session refuses those, scripts/prep_xml.py). Without one, the generator page opens.
        $xmlOk = @(foreach ($d in $script:LocalDirs) { Get-ChildItem $d -Recurse -Depth 2 -File -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -match '^autounattend(\.e2e)?\.xml$' -and ($TargetImage -or $_.Name -notmatch '\.e2e\.xml$') } })
        foreach ($x in @($xmlOk)) { if ([IO.File]::ReadAllText($x.FullName) -cmatch '([A-Z0-9]{5}-){4}[A-Z0-9]{5}') { Say "Not using $($x.FullName): it contains a product key (DonkeyBox refuses those)" Yellow } }
        $xmlOk = @($xmlOk | Where-Object { [IO.File]::ReadAllText($_.FullName) -cnotmatch '([A-Z0-9]{5}-){4}[A-Z0-9]{5}' })
        $haveXml = ($xmlOk.Count -gt 0) -or (Test-Path "$P2\windows\autounattend.xml")
        if (-not $haveXml) {   # the generator, pre-filled with DonkeyBox's settings (the link inside the sample answer file)
            $gen = [regex]::Match((Get-Content "$KitDir\windows\autounattend.sample.xml" -Raw), '<!--(https://schneegans\.de/windows/unattend-generator/\?[^<]*)-->').Groups[1].Value
            if (-not $gen) { $gen = 'https://schneegans.de/windows/unattend-generator/' }
            $id = Request-Web 'Your Windows answer file: check the settings, then press Download .xml file' ([Net.WebUtility]::HtmlDecode($gen)) $WebDl 'autounattend.*\.xml$'
            if ($id) { $webWait += , @($id, 'Answer file') }
        }
        if (-not $haveIso) {
            $id = Request-Web 'Windows 11 ISO: picking "Windows 11 (multi-edition ISO for x64 devices)", English (United States), 64-bit Download for you (click them yourself if it stalls)' 'https://www.microsoft.com/software-download/windows11' $WebDl '\.iso$' 'win11iso'
            if ($id) { $webWait += , @($id, 'Windows 11 ISO') }
        }
    }
    $pre = Join-Path $Work 'payload'   # downloaded earlier on this PC (payload.py build %LOCALAPPDATA%\DonkeyBox\payload)
    if (-not $Refresh -and -not $NoLocal -and (Test-Path "$pre\SHA256SUMS")) {
        Say "Copying the payload already downloaded on this PC ($pre)"
        $skip = @('private'); if ($noWin) { $skip += 'windows', 'virtio' }; if ($noMac) { $skip += 'macos' }   # what the menu switched off stays off the stick
        robocopy $pre "$P2\" /E /NFL /NDL /NJH /XD $skip | Out-Host
        if ($LASTEXITCODE -ge 8) { throw "Copying $pre to the payload partition failed (robocopy $LASTEXITCODE)." }
    }
    $pa = @($cmd, "$P2/", '--rom', (Join-Path $Work 'dkong.zip')) + $fromArgs
    if ($P3) {   # the Mac VM's partition: install.sh first, so its SHA256SUMS covers it
        [IO.File]::WriteAllText("$P3\install.sh", ([IO.File]::ReadAllText("$KitDir\scripts\macos\install.sh") -replace "`r", ''), (New-Object Text.UTF8Encoding $false))
        $pa += '--macinst', "$P3/"
    }   # the ROM checked with MAME above, wherever -NoLocal looks
    if ($NoFetch) { $pa += '--no-fetch' }; if ($AI) { $pa += '--ai' }
    if ($TargetImage) { $pa += '--practice' }   # a practice image may take the test answer file; a real stick never
    $only = Get-DbxPayloadItems $script:Choice
    if ($only) { $pa += '--only', ($only -join ','); Say "Payload: only what your choices use ($($only -join ', '))" }
    Say "Payload: $cmd (local copies first$(if ($NoFetch) { ', no downloads' }))"
    $rc = Invoke-Payload $pa
    if ($webWait) {   # the page downloads: wait for them, then put them in the payload too
        foreach ($w in $webWait) { [void](Wait-Web $w[0] $w[1]) }
        if ($script:LocalDirs -notcontains $WebDl) { $script:LocalDirs += $WebDl; $pa += '--from', $WebDl }
        $script:Missing.Clear(); Say 'Payload: adding what came from the web pages'
        $rc = Invoke-Payload $pa
    }
    if ($rc -eq 2) { Say "Payload incomplete: $($script:Missing.Count) item(s) missing (listed above). The stick still gets its live partition." Yellow }
    elseif ($rc -ne 0) { throw "payload.py $cmd failed (exit $rc)." }
    # Read the stick back (review M11): a bad or fake-capacity stick shows up now, not on the day you need it.
    if (-not $NoVerify) {
        Say 'Reading the stick back against its SHA256SUMS (-NoVerify skips this)'
        foreach ($r in @("$P2/") + @(if ($P3) { "$P3/" })) {
            if ((Invoke-Payload @('verify', $r)) -ne 0) { throw "The stick doesn't read back what was written ($r, FAIL lines above). Try another stick, or run again." }
        }
    }
    if ($Refresh) {
        if ($P1 -and (Test-Path "$P1\donkeybox")) { Restore-Msdm $P1 $P2 }
        Export-LaptopDrivers $P2
        Say "Payload refreshed. Live partition untouched." Green
        Stop-DbxGame
        if ($script:Attached) { Dismount-DiskImage -ImagePath $script:Attached | Out-Null }
        if ($Log) { Stop-Transcript | Out-Null }; return
    }
}

# ---- 3. Live partition: Ubuntu from the payload's ISO (no download), the kit, the ROM, the autostart seed ----
$iso = Get-ChildItem "$P2\ubuntu" -Filter 'ubuntu-24.04*-desktop-amd64.iso' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
if (-not $iso) { throw "No Ubuntu ISO in $P2\ubuntu: the live partition is built from it. Run without -LiveOnly (or -Refresh) first." }
$sumLine = Get-Content "$P2\SHA256SUMS" -ErrorAction SilentlyContinue | Where-Object { $_ -match [regex]::Escape("ubuntu/$($iso.Name)") } | Select-Object -First 1
if ($sumLine) {
    Say "Checking $($iso.Name) against the payload's SHA256SUMS"
    if ((Sha $iso.FullName) -ne ($sumLine -split '\s+')[0].ToUpper()) { throw "$($iso.Name) on the payload doesn't match SHA256SUMS. Refresh the payload." }
    Say 'Ubuntu ISO: SHA256 MATCH' Green
}
$dst = "$P1\"
$img = Mount-DiskImage -ImagePath $iso.FullName -PassThru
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
        Copy-Metered 'Live partition' $f.FullName $to $total ([ref]$done) ([ref]$ema) ([ref]$last)
    }
    Show-Meter 'Live partition' $done $total ([ref]$ema) ([ref]$last) -Force; Write-Host ''
} finally { Dismount-DiskImage -ImagePath $iso.FullName | Out-Null }

# DonkeyBox starts by itself in the live session: cloud-init NoCloud seed (from the stick) + no casper persistence
# (casper would otherwise take the stick's free space for a "writable" partition).
foreach ($c in 'boot\grub\grub.cfg', 'boot\grub\loopback.cfg') {
    $f = Join-Path $dst $c; if (-not (Test-Path $f)) { continue }
    $t = [IO.File]::ReadAllText($f)
    if ($t -notmatch 'ds=nocloud') {
        $t = [regex]::Replace($t, '(?m)^(\s*linux\s+/casper/\S+)([^\r\n]*?)(\s---)', '$1$2 nopersistent ''ds=nocloud;s=file:///cdrom/nocloud/''$3')
        [IO.File]::WriteAllText($f, $t, (New-Object Text.UTF8Encoding $false))
    }
}
Say 'Boot menu: DonkeyBox starts by itself (cloud-init seed), no persistence partition' Green

Say 'Copying the DonkeyBox kit and Donkey Kong to the stick'
robocopy $KitDir "${dst}donkeybox" /E /NFL /NDL /NJH /NJS /XD .git dist __pycache__ | Out-Null
if (Test-Path "$KitDir\stick\nocloud") { robocopy "$KitDir\stick\nocloud" "${dst}nocloud" /E /NFL /NDL /NJH /NJS | Out-Null }
New-Item -ItemType Directory -Force -Path "${dst}donkeybox\roms" | Out-Null
Copy-Item "$Work\dkong.zip" "${dst}donkeybox\roms\dkong.zip"
# Extras that sit next to your ROM ride along too (they're yours, never in the repo):
#   ape.txt -> banner art;  phase.wav / done.wav / fail.wav -> sounds
$RomDir = Split-Path -Parent $Rom
# bigsad's Pac-Man (optional, yours): pacman.zip, and puckman.zip for a split set, next to dkong.zip
foreach ($z in 'pacman','puckman') { if (Test-Path "$RomDir\$z.zip") { Copy-Item "$RomDir\$z.zip" "${dst}donkeybox\roms\$z.zip"; Say "Your $z.zip is on board (bigsad)" Green } }
if (Test-Path "$RomDir\ape.txt") { New-Item -ItemType Directory -Force -Path "${dst}donkeybox\art" | Out-Null; Copy-Item "$RomDir\ape.txt" "${dst}donkeybox\art\ape.txt"; Say 'Your banner art is on board' Green }
foreach ($w in 'phase','done','fail') {
    if (Test-Path "$RomDir\$w.wav") { New-Item -ItemType Directory -Force -Path "${dst}donkeybox\sounds" | Out-Null; Copy-Item "$RomDir\$w.wav" "${dst}donkeybox\sounds\$w.wav"; Say "Your $w.wav is on board" Green }
}
foreach ($f in 'donkeybox.conf', 'donkeybox-test.pub') { if (Test-Path "$Keep\$f") { Copy-Item "$Keep\$f" "$dst$f" -Force; Say "Kept the stick's $f" Green } }
if ($script:MenuBlock) {   # the menu's choices go last in the stick's conf, so they win; LF endings, since bash reads it
    $cf = "${dst}donkeybox.conf"; $had = if (Test-Path $cf) { [IO.File]::ReadAllText($cf) } else { '' }
    [IO.File]::WriteAllText($cf, (Join-DbxConf $had $script:MenuBlock), (New-Object Text.UTF8Encoding $false))
    Say 'Your setup menu choices are on the stick (donkeybox.conf)' Green
}
Assert-DbxRealStick $dst
Restore-Msdm $P1 $(if ($LiveOnly) { $null } else { $P2 })
if (-not $LiveOnly) { Export-LaptopDrivers $P2 }
# The dated keep folder stays (a copy of msdm.bin off the stick); only its settings files go.
foreach ($f in 'donkeybox.conf', 'donkeybox-test.pub') { Remove-Item "$Keep\$f" -Force -ErrorAction SilentlyContinue }

$script:PanelStatus = 'Stick ready'
Say "Stick ready: DONKEYBOX ($P1) + DBXPAYLOAD ($P2)$(if ($P3) { " + DBXMACINST ($P3)" }). DonkeyBox starts by itself in the live session." Green
if ($script:Missing.Count) { Say "Missing from the payload ($($script:Missing.Count)): the install refuses to start until they're there (-Refresh)." Yellow; $script:Missing | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow } }
if ($script:Attached) { Dismount-DiskImage -ImagePath $script:Attached | Out-Null; $script:Attached = $null; Say "Disk image detached: $TargetImage" Green }
Stop-DbxGame   # the build is done: game and window close (Beast, Jan 1)
if ($Log) { Stop-Transcript | Out-Null }

# ---- 4. One-time boot into the stick (only if you reboot now; answer N for a VirtualBox practice run) ----
if ($NoReboot -or $TargetImage -or $Yes) { Say 'Not rebooting.' Green; return }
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
Say 'Before you start the stick: in the BIOS (F1 at the Lenovo logo) turn Secure Boot OFF and Virtualization ON.' Yellow
Say 'The Windows and macOS entries in the boot menu are not signed yet, so they do not start with Secure Boot on.'
Ask 'Press Enter to reboot' | Out-Null
shutdown /r /t 5
