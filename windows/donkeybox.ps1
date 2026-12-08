<#
  DonkeyBox Stage 0: run on the factory Windows of a new laptop. Needs: internet, a blank USB stick (16 GB+), your dkong.zip.
  This one file carries the whole DonkeyBox kit inside it.

  One-liner (Administrator PowerShell):
      irm https://raw.githubusercontent.com/xegio/donkeybox/main/dist/donkeybox.ps1 | iex
  Or from a file:   powershell -ExecutionPolicy Bypass -File .\donkeybox.ps1

  Dumb on purpose: asks for the ROM, builds the Ubuntu live stick with the kit and ROM on it, reboots into it.
  Nothing on the laptop's SSD is touched. Firmware key, SSD wipe and installs happen in the live session.

  STATUS: 0.1.0-alpha, UNTESTED. Build with tools/bundle.sh; dist/donkeybox.ps1 is the one to use.
#>
$ErrorActionPreference = 'Stop'
$Seed     = $PSScriptRoot                          # empty when run through irm | iex
$Work     = Join-Path $env:LOCALAPPDATA 'DonkeyBox'   # laptop SSD: downloads + a safe copy of the ROM
$Release  = 'https://releases.ubuntu.com/24.04'
$Kit      = '@@DONKEYBOX_KIT@@'                       # base64 zip of the repo, filled in by tools/bundle.sh

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this from PowerShell opened as Administrator.'
}
if ($Kit.StartsWith('@@')) { throw 'This is the unbundled template. Use dist/donkeybox.ps1 (built by tools/bundle.sh).' }

# ---- Donkey Kong is a mandatory install step. No ROM, no DonkeyBox. ----
$Rom = if ($Seed -and (Test-Path (Join-Path $Seed 'dkong.zip'))) { Join-Path $Seed 'dkong.zip' } else { $null }
if (-not $Rom) {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'DonkeyBox: pick your Donkey Kong ROM (dkong.zip). This step is mandatory.'
    $dlg.Filter = 'Donkey Kong ROM (dkong.zip)|dkong.zip|ZIP files (*.zip)|*.zip'
    if ($dlg.ShowDialog() -ne 'OK') { throw 'No ROM, no DonkeyBox.' }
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
$default = $usb[0].Number
$num = Read-Host "Disk number of the stick [$default]"
if (-not $num) { $num = $default }
$disk = Get-Disk -Number $num
if ($disk.BusType -ne 'USB') { throw "Disk $num is not a USB disk. Refusing." }
Write-Host "This ERASES disk $num ($($disk.FriendlyName), $(Human $disk.Size))." -ForegroundColor Red
if ((Read-Host 'Type ERASE to continue') -cne 'ERASE') { throw 'Stopped. Nothing changed.' }

# ---- 3. FAT32 stick with the ISO's files (UEFI boots it directly; the stick stays writable) ----
if ($disk.IsOffline) { Set-Disk -Number $num -IsOffline $false }   # test-vm.ps1 leaves the stick offline
if ($disk.IsReadOnly) { Set-Disk -Number $num -IsReadOnly $false }
Clear-Disk -Number $num -RemoveData -RemoveOEM -Confirm:$false
Initialize-Disk -Number $num -PartitionStyle GPT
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
        New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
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

Say 'Stick ready. In the live session run:  sudo /cdrom/donkeybox/scripts/donkeybox.sh' Green

# ---- 5. One-time boot into the stick (only if you reboot now; answer N for a VirtualBox practice run) ----
if ((Read-Host 'Reboot into the stick now? [Y/n]  (N = keep Windows running, e.g. for test-vm.ps1)') -match '^[Nn]') {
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
Read-Host 'Press Enter to reboot' | Out-Null
shutdown /r /t 5
