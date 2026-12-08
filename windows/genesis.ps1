<#
  Genesis Stage 0: run on the factory Windows of a new laptop.
  Dumb on purpose: builds the Genesis stick and reboots into it. Nothing on the laptop's SSD is touched.
  Everything else (firmware key, wiping the SSD, installs) happens in the Ubuntu live session.

  Run from an elevated PowerShell in the unzipped genesis folder:
      powershell -ExecutionPolicy Bypass -File .\windows\genesis.ps1

  STATUS: 0.1.0-alpha, UNTESTED.
#>
#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'
$Repo     = Split-Path -Parent $PSScriptRoot
$Version  = (Get-Content "$Repo\VERSION" -ErrorAction SilentlyContinue) -join ''
$Work     = Join-Path $env:LOCALAPPDATA 'Genesis'   # downloads go to the laptop SSD, never the stick
$Release  = 'https://releases.ubuntu.com/24.04'
New-Item -ItemType Directory -Force -Path $Work | Out-Null

function Say($m, $c = 'Cyan') { Write-Host ("[{0}] {1}" -f (Get-Date -f HH:mm:ss), $m) -ForegroundColor $c }
function Human([double]$b) { $u = 'B','KiB','MiB','GiB','TiB'; $i = 0; while ($b -ge 1024 -and $i -lt 4) { $b /= 1024; $i++ }; '{0:N2} {1}' -f $b, $u[$i] }

# Colored bar, percent, GiB, rate and an ETA smoothed by an exponential moving average.
function Show-Meter($label, [long]$done, [long]$total, [ref]$ema, [ref]$last) {
    $now = Get-Date
    $dt = ($now - $last.Value.t).TotalSeconds
    if ($dt -lt 0.5) { return }
    $inst = ($done - $last.Value.b) / $dt
    $ema.Value = if ($ema.Value -eq 0) { $inst } else { 0.15 * $inst + 0.85 * $ema.Value }
    $last.Value = @{ t = $now; b = $done }
    $pct = if ($total -gt 0) { [math]::Min(100, [int](100 * $done / $total)) } else { 0 }
    $fill = [int]($pct * 30 / 100)
    $eta = if ($ema.Value -gt 0 -and $total -gt 0) { [TimeSpan]::FromSeconds(($total - $done) / $ema.Value).ToString('hh\:mm\:ss') } else { '--:--:--' }
    Write-Host -NoNewline ("`r{0} " -f $label)
    Write-Host -NoNewline (('█' * $fill) + ('░' * (30 - $fill))) -ForegroundColor Green
    Write-Host -NoNewline (" {0,3}%  {1} / {2}  {3}/s  ETA {4}   " -f $pct, (Human $done), (Human $total), (Human $ema.Value), $eta)
}

function Copy-Metered($label, $src, $dst, [long]$total, [ref]$doneRef, [ref]$ema, [ref]$last) {
    $in = [IO.File]::OpenRead($src); $out = [IO.File]::Create($dst)
    try {
        $buf = New-Object byte[] (4MB)
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $out.Write($buf, 0, $n); $doneRef.Value += $n
            Show-Meter $label $doneRef.Value $total $ema $last
        }
    } finally { $in.Close(); $out.Close() }
}

function Get-Download($url, $file) {
    $h = New-Object Net.Http.HttpClient
    $r = $h.GetAsync($url, [Net.Http.HttpCompletionOption]::ResponseHeadersRead).Result
    $r.EnsureSuccessStatusCode() | Out-Null
    $total = $r.Content.Headers.ContentLength
    if ((Test-Path $file) -and (Get-Item $file).Length -eq $total) { Say "Already downloaded: $(Split-Path -Leaf $file)" Green; return }
    $in = $r.Content.ReadAsStreamAsync().Result; $out = [IO.File]::Create($file)
    $ema = 0; $last = @{ t = Get-Date; b = 0 }; [long]$done = 0
    try {
        $buf = New-Object byte[] (1MB)
        while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
            $out.Write($buf, 0, $n); $done += $n
            Show-Meter 'Download' $done $total ([ref]$ema) ([ref]$last)
        }
    } finally { $out.Close(); $in.Close(); $h.Dispose() }
    Write-Host ''
}

Say "Genesis $Version - Stage 0 (Windows): build the stick, then reboot into it" Yellow

# ---- 1. Latest Ubuntu 24.04.x desktop ISO, checked against Canonical's SHA256SUMS ----
$sums = (Invoke-WebRequest "$Release/SHA256SUMS" -UseBasicParsing).Content -split "`n" |
        Where-Object { $_ -match 'ubuntu-24\.04[.\d]*-desktop-amd64\.iso' } | Select-Object -Last 1
$sha, $name = ($sums -replace '\*', '') -split '\s+', 2
$iso = Join-Path $Work $name.Trim()
Say "Ubuntu: $name"
Get-Download "$Release/$($name.Trim())" $iso
Say 'Verifying SHA256...'
if ((Get-FileHash $iso -Algorithm SHA256).Hash -ne $sha.ToUpper()) { Remove-Item $iso; throw 'Checksum mismatch: deleted the ISO, run again.' }
Say 'Checksum OK' Green

# ---- 2. Pick the USB stick ----
$usb = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' })
if (-not $usb) { throw 'No USB stick found. Plug one in (16 GB or larger) and run again.' }
$usb | Format-Table Number, FriendlyName, @{n='Size';e={Human $_.Size}} | Out-Host
$num = Read-Host "Disk number of the stick [$($usb[0].Number)]"
if (-not $num) { $num = $usb[0].Number }
$disk = Get-Disk -Number $num
if ($disk.BusType -ne 'USB') { throw "Disk $num is not a USB disk. Refusing." }
Write-Host "This ERASES disk $num ($($disk.FriendlyName), $(Human $disk.Size))." -ForegroundColor Red
if ((Read-Host 'Type ERASE to continue') -cne 'ERASE') { throw 'Stopped. Nothing changed.' }

# ---- 3. FAT32 stick with the ISO's files (UEFI boots it directly; the stick stays writable) ----
Clear-Disk -Number $num -RemoveData -RemoveOEM -Confirm:$false
Initialize-Disk -Number $num -PartitionStyle GPT
$part = New-Partition -DiskNumber $num -Size 16GB -AssignDriveLetter
Format-Volume -Partition $part -FileSystem FAT32 -NewFileSystemLabel 'GENESIS' -Confirm:$false | Out-Null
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
        New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
        Copy-Metered 'Stick' $f.FullName $to $total ([ref]$done) ([ref]$ema) ([ref]$last)
    }
    Write-Host ''
} finally { Dismount-DiskImage -ImagePath $iso | Out-Null }

# ---- 4. The Genesis kit itself (plus roms/ if you put dkong.zip there) ----
Say 'Copying the Genesis kit to the stick'
robocopy $Repo "${dst}genesis" /E /XD .git private /NFL /NDL /NJH /NJS | Out-Null
if (-not (Test-Path "${dst}genesis\roms\dkong.zip")) {
    Say 'Reminder: Donkey Kong is mandatory. Put dkong.zip in genesis\roms\ on the stick.' Yellow
}
Say 'Stick ready' Green

# ---- 5. One-time boot into the stick ----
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
if ((Read-Host 'Reboot now? [Y/n]') -notmatch '^[Nn]') { shutdown /r /t 5 }
