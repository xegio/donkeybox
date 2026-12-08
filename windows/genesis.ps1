<#
  Genesis Stage 0: run on the factory Windows of a new laptop.
  The seed stick holds just two files in its root:  genesis.ps1  and  dkong.zip
  This file carries the whole Genesis kit inside it (the repo is private, so nothing is fetched from GitHub).

  Dumb on purpose: rebuilds that same stick as the Ubuntu live stick with the kit on it, then reboots into it.
  Nothing on the laptop's SSD is touched. Firmware key, SSD wipe and installs happen in the live session.

  Run from an elevated PowerShell:   powershell -ExecutionPolicy Bypass -File E:\genesis.ps1

  STATUS: 0.1.0-alpha, UNTESTED. Build this file with tools/bundle.sh; dist/genesis.ps1 is the one to use.
#>
#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'
$Seed     = $PSScriptRoot                          # the stick this was started from
$Work     = Join-Path $env:LOCALAPPDATA 'Genesis'   # laptop SSD: downloads + a safe copy of the seed files
$Release  = 'https://releases.ubuntu.com/24.04'
$Kit      = '@@GENESIS_KIT@@'                       # base64 zip of the repo, filled in by tools/bundle.sh

# Donkey Kong is a mandatory install step. No ROM, no Genesis.
if (-not (Test-Path (Join-Path $Seed 'dkong.zip'))) {
    Write-Host "No dkong.zip next to genesis.ps1 in $Seed. Genesis refuses to run without Donkey Kong." -ForegroundColor Red
    exit 1
}
if ($Kit.StartsWith('@@')) { throw 'This is the unbundled template. Use dist/genesis.ps1 (built by tools/bundle.sh).' }

New-Item -ItemType Directory -Force -Path $Work | Out-Null
Set-Location $Work                                   # never sit on the stick we are about to erase
Copy-Item (Join-Path $Seed 'dkong.zip') $Work -Force
Copy-Item $PSCommandPath (Join-Path $Work 'genesis.ps1') -Force
$KitDir = Join-Path $Work 'kit'
if (Test-Path $KitDir) { Remove-Item $KitDir -Recurse -Force }
[IO.File]::WriteAllBytes("$Work\kit.zip", [Convert]::FromBase64String($Kit))
Expand-Archive "$Work\kit.zip" $KitDir -Force
$Version  = (Get-Content "$KitDir\VERSION" -ErrorAction SilentlyContinue) -join ''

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
$seedDisk = (Get-Partition -DriveLetter $Seed.Substring(0,1) -ErrorAction SilentlyContinue).DiskNumber
$default = if ($null -ne $seedDisk) { $seedDisk } else { $usb[0].Number }
$num = Read-Host "Disk number of the stick [$default = the stick genesis.ps1 came from]"
if (-not $num) { $num = $default }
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

# ---- 4. The Genesis kit, the ROM, and the two seed files back in the root ----
Say 'Copying the Genesis kit and Donkey Kong to the stick'
robocopy $KitDir "${dst}genesis" /E /NFL /NDL /NJH /NJS | Out-Null
New-Item -ItemType Directory -Force -Path "${dst}genesis\roms" | Out-Null
Copy-Item "$Work\dkong.zip" "${dst}genesis\roms\dkong.zip"
Copy-Item "$Work\dkong.zip", "$Work\genesis.ps1" $dst
Say 'Stick ready. In the live session run:  sudo /cdrom/genesis/scripts/genesis.sh' Green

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
