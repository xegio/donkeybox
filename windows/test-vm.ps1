# DonkeyBox practice run: a VirtualBox VM that looks like the real laptop, so the whole install can be
# rehearsed without wiping anything real.
#
# - Your laptop's real MSDM table (Windows key) is put into the VM's firmware, so DonkeyBox finds it
# exactly like on the real machine. The file stays in %LOCALAPPDATA%\DonkeyBox\test, never in the repo.
# - Lenovo SMBIOS identity copied from this PC.
# - 4 TB NVMe disk that only uses the space actually written (sparse VDI): expect 150-250 GB on your drive.
# - Nested virtualization on, so DonkeyBox can build its Windows and macOS VMs inside.
# - Boots your real DonkeyBox stick (raw USB passthrough).
# - Writes a donkeybox.conf to the stick with test-friendly settings (smaller VMs, one small model).
#
# Steps:
# 1. Build the stick as normal (the one-liner), but answer N at "Reboot now?".
# 2. Administrator PowerShell:  irm https://raw.githubusercontent.com/xegio/donkeybox/main/windows/test-vm.ps1 | iex
# 3. Watch it run in the VirtualBox window. In the live session: sudo /cdrom/donkeybox/scripts/donkeybox.sh
#
# Undo afterwards (deletes the VM and its disk, puts the stick back online; the download cache stays):
# & ([scriptblock]::Create((irm https://raw.githubusercontent.com/xegio/donkeybox/main/windows/test-vm.ps1))) -Remove
#
# Hands-off test mode: the stick conf gets TEST_MODE=yes and a random TEST_PASSWORD (shown once, also kept in
# %LOCALAPPDATA%\DonkeyBox\test\test-password.txt). DonkeyBox then answers its own questions with it, and the VM
# is reachable over SSH on this PC with the key in %LOCALAPPDATA%\DonkeyBox\test\ssh (no password):  ssh -p 2222 ubuntu@127.0.0.1 (live)  or  ssh -p 2222 beast@127.0.0.1 (installed).
# Big downloads (Ubuntu/Windows ISOs, macOS recovery) are kept on a 64 GB cache disk that survives -Remove.
# Video of the whole run (only the VM's screen, through every reboot):  ... test-vm.ps1 -Record
#   -> screens\run-<time>.webm; speed it up with tools/timelapse.sh
# Snapshots per milestone:  ... test-vm.ps1 -Snap after-live   /   -Restore after-live   /   -Snaps
#
# STATUS: 0.4.0-alpha, drives the hands-off practice runs (window test 3 passed, 2026-12-10).
# Ready-to-go stick / end-to-end runs (no questions):
#   -TargetImage F.vhd   boot a stick built into a disk image by donkeybox.ps1 -TargetImage (instead of the USB stick)
#   -StickDisk N         the USB stick by disk number (no question)
#   -Offline             the VM's network cable is unplugged: the install must work from the stick's payload alone
#   -Guests real|fake    real Windows/macOS installers (default) or the tiny stand-ins
#   -NoMacOS             leave the macOS VM out of this run
#   -SerialLog F         the VM's first serial port goes to this file (DonkeyBox writes DBX / DBX-PAUSE / DBX-RESULT
#                        lines there); the second is the pipe \\.\pipe\donkeybox-com2, where the host answers "continue"
#   -AskMe               normal mode: DonkeyBox asks every question, as on the real laptop, and someone types the
#                        answers in the VM's window. No TEST_ lines and no SSH key go on the stick; implies real guests.
#   -KeepConf            a real stick as built: leave its donkeybox.conf and boot files alone (no practice settings,
#                        no TEST_ lines, no SSH key); implies -AskMe. You answer DonkeyBox's questions in the VM window.
#   -Kick                type the start command into the running VM (if DonkeyBox didn't start by itself)
#   -SecureBootTest      the Secure Boot practice run (docs/secure-boot.md): the conf gets SB_MOK=yes, so the blue key
#                        screen (MokManager) comes up at the restart after the install; a blank 1 GB "old drive" disk is
#                        attached too (SATA port 3) for the "Copy from old drive" rehearsal
#   -SecureBoot on|off   flip Secure Boot in the VM's firmware (VM powered off first), like F1 > Security on the laptop:
#                        Microsoft's keys and Oracle's platform key are enrolled the first time; MOK list and boot entries stay
param([switch]$Remove, [string]$Snap, [string]$Restore, [switch]$Snaps, [switch]$Record,
      [string]$TargetImage = '', [int]$StickDisk = -1, [switch]$Offline, [ValidateSet('real','fake')][string]$Guests = 'real',
      [switch]$NoMacOS, [string]$SerialLog = '', [switch]$Kick, [switch]$AskMe, [switch]$KeepConf,
      [switch]$NoNested,   # -NoNested: no Windows/macOS VMs possible inside; DonkeyBox stops at the Windows step (no host reset risk)
      [string]$Name = 'donkeybox-test',   # -Name: a second practice VM next to a kept one (own folder and disk)
      [ValidateRange(8,64)][int]$MemoryGB = 32,   # -MemoryGB 16: leave the host room when other heavy work runs
      [switch]$SecureBootTest, [ValidateSet('','on','off')][string]$SecureBoot = '')   # Secure Boot practice run (see above)
trap { Write-Host ("test-vm stopped at script line {0}: {1}" -f $_.InvocationInfo.ScriptLineNumber, "$($_.InvocationInfo.Line)".Trim()) -ForegroundColor Red; Write-Host "Error: $($_.Exception.Message)" -ForegroundColor Red; break }
$ErrorActionPreference = 'Stop'
if ($KeepConf) { $AskMe = $true }   # the stick's own settings: normal mode, someone answers the questions
$Dir   = Join-Path $env:LOCALAPPDATA 'DonkeyBox\test'
$VBox  = Join-Path $env:ProgramFiles 'Oracle\VirtualBox\VBoxManage.exe'
function Say($m, $c = 'Cyan') { Write-Host ("[{0}] {1}" -f (Get-Date -f HH:mm:ss), $m) -ForegroundColor $c }
function VBM { $ErrorActionPreference = 'Continue'; & $VBox @args; if ($LASTEXITCODE) { throw "VBoxManage $($args[0]) failed" } }   # Continue: its 0%...100% progress on stderr is not an error

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this from PowerShell opened as Administrator (raw USB access needs it).'
}
if (-not (Test-Path $VBox)) {
    throw 'VirtualBox is not installed. Install it with:  winget install Oracle.VirtualBox   then run this again.'
}
New-Item -ItemType Directory -Force -Path $Dir | Out-Null
$Cache = Join-Path $Dir 'donkeybox-cache.vdi'   # 64 GiB download cache (DBXCACHE), kept between test VMs
# Forget and delete a leftover disk file (from an earlier VM that didn't unregister cleanly), so createmedium can't trip on it.
function Drop-Medium([string]$f) {
    if (-not (Test-Path $f)) { return }
    $ErrorActionPreference = 'Continue'; & $VBox closemedium disk $f 2>$null | Out-Null; $ErrorActionPreference = 'Stop'
    Remove-Item $f -Force
}
function Detach-Cache { $ErrorActionPreference = 'Continue'   # unregistervm --delete deletes attached disks: keep the cache and a -TargetImage stick
    foreach ($port in 1, 0) { & $VBox storageattach $Name --storagectl SATA --port $port --device 0 --medium none 2>$null | Out-Null }; $ErrorActionPreference = 'Stop' }

# The stick-holding helper (see step 3): runs hidden until the VM powers off.
$HoldScript = Join-Path $Dir 'hold-stick.ps1'
$HoldCode = @'
param([string]$VBox, [string]$Name, [string]$Ready, [string]$Letters)
$ErrorActionPreference = 'Stop'
Add-Type @"
using System; using System.Runtime.InteropServices; using Microsoft.Win32.SafeHandles;
public static class DbxStick {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
  static extern SafeFileHandle CreateFile(string n, uint a, uint s, IntPtr sa, uint c, uint f, IntPtr t);
  [DllImport("kernel32.dll", SetLastError=true)]
  static extern bool DeviceIoControl(SafeFileHandle h, uint code, IntPtr i, uint il, IntPtr o, uint ol, out uint r, IntPtr ov);
  static void Io(SafeFileHandle h, uint code, string what, bool must) {
    uint r;
    if (!DeviceIoControl(h, code, IntPtr.Zero, 0, IntPtr.Zero, 0, out r, IntPtr.Zero) && must)
      throw new Exception(what + " failed (Windows error " + Marshal.GetLastWin32Error() + ")");
  }
  public static SafeFileHandle Hold(string letter) {
    var h = CreateFile(@"\\.\" + letter + ":", 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h.IsInvalid) throw new Exception("opening " + letter + ": failed (Windows error " + Marshal.GetLastWin32Error() + ")");
    // FSCTL_LOCK_VOLUME. Windows (Defender, indexer) often still has the files just written open: retry ~30 s.
    for (int i = 0; ; i++) {
      uint r;
      if (DeviceIoControl(h, 0x90018, IntPtr.Zero, 0, IntPtr.Zero, 0, out r, IntPtr.Zero)) break;
      if (i >= 60) throw new Exception("locking " + letter + ": failed (Windows error " + Marshal.GetLastWin32Error() + ", something keeps a file open on it)");
      System.Threading.Thread.Sleep(500);
    }
    Io(h, 0x90020, "dismounting " + letter + ":", true); // FSCTL_DISMOUNT_VOLUME
    Io(h, 0x56C008, "", false);                          // IOCTL_VOLUME_ONLINE: raw writes stay allowed
    return h;
  }
}
"@
$held = @()
try { foreach ($l in ($Letters -split ',' | Where-Object { $_ })) { $held += [DbxStick]::Hold($l) } }
catch { Set-Content $Ready "$($_.Exception.Message)"; exit 1 }
Set-Content $Ready 'ok'
# Hold until the VM has run and stopped (or never shows up within 5 minutes). Never die on a failed check:
# PS 5.1 turns VBoxManage's stderr into a fatal error under 'Stop', and a dead helper hands the stick back to
# Windows mid-run (practice run 5). "list runningvms" also never touches the VM's session lock.
$ErrorActionPreference = 'Continue'
$seen = $false; $gone = 0; $t0 = Get-Date
while ($true) {
    Start-Sleep 5
    $running = $null
    try { $running = (& $VBox list runningvms 2>$null) -join "`n" } catch { $running = $null }
    if ($null -eq $running) { continue }                       # check failed: just try again
    if ($running -match ('"' + [regex]::Escape($Name) + '"')) { $seen = $true; $gone = 0; continue }
    if ($seen) { $gone++; if ($gone -ge 3) { break } }           # stopped for 15 s: really off
    elseif (((Get-Date) - $t0).TotalMinutes -gt 5) { break }
}
$held | ForEach-Object { $_.Dispose() }
'@
function Stop-StickHold {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -like '*hold-stick.ps1*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

if ($Kick) {   # Ubuntu live desktop: Ctrl+Alt+T opens a terminal, then the start command + Enter
    VBM controlvm $Name keyboardputscancode 1d 38 14 94 b8 9d | Out-Null; Start-Sleep 4
    VBM controlvm $Name keyboardputstring 'sudo bash /cdrom/donkeybox/scripts/donkeybox.sh' | Out-Null
    VBM controlvm $Name keyboardputscancode 1c 9c | Out-Null
    Say 'Typed the DonkeyBox start command into the VM.' Green; return
}
if ($SecureBoot) {   # like the BIOS switch: keys enrolled once (MS KEK/db + Oracle PK), then Secure Boot on or off
    $ErrorActionPreference = 'Continue'; & $VBox controlvm $Name acpipowerbutton 2>$null | Out-Null
    for ($i = 0; $i -lt 60 -and ((& $VBox showvminfo $Name --machinereadable) -match '^VMState="running"'); $i++) { Start-Sleep 2 }
    & $VBox controlvm $Name poweroff 2>$null | Out-Null; Start-Sleep 2; $ErrorActionPreference = 'Stop'
    $keys = Join-Path $Dir "$Name\secureboot-keys-enrolled"
    if ($SecureBoot -eq 'on' -and -not (Test-Path $keys)) {
        VBM modifynvram $Name enrollmssignatures | Out-Null; VBM modifynvram $Name enrollorclpk | Out-Null
        New-Item -ItemType File -Force $keys | Out-Null; Say 'Microsoft keys and the platform key enrolled in the VM firmware.' Green
    }
    if ($SecureBoot -eq 'on' -or (Test-Path $keys)) { VBM modifynvram $Name secureboot $(if ($SecureBoot -eq 'on') { '--enable' } else { '--disable' }) | Out-Null }
    VBM startvm $Name | Out-Null
    Say "Secure Boot $($SecureBoot.ToUpper()) in the VM firmware; VM started." Green; return
}
if ($Snaps) { VBM snapshot $Name list; return }
if ($Snap) { VBM snapshot $Name take $Snap --live | Out-Null; Say "Snapshot '$Snap' taken." Green; return }
if ($Restore) {
    $ErrorActionPreference = 'Continue'; & $VBox controlvm $Name poweroff 2>$null | Out-Null; Start-Sleep 2; $ErrorActionPreference = 'Stop'
    VBM snapshot $Name restore $Restore | Out-Null; VBM startvm $Name | Out-Null
    Say "Back at snapshot '$Restore' and running." Green; return
}

if ($Remove) {
    $ErrorActionPreference = 'Continue'   # PS 5.1: redirected native stderr would otherwise stop the script
    # A VM that ran from a practice disk image (-TargetImage) never touched the USB stick: leave the stick's .vmdk (another
    # test VM may use it), its hold and the USB disks alone (Gamma, Dec 31).
    $fromImage = Test-Path (Join-Path $Dir "$Name\from-image.txt")
    & $VBox controlvm $Name poweroff 2>$null | Out-Null
    Start-Sleep 2; Detach-Cache; $ErrorActionPreference = 'Continue'
    & $VBox unregistervm $Name --delete 2>$null | Out-Null
    Drop-Medium (Join-Path $Dir "$Name\donkeybox-ssd.vdi")
    if ($fromImage) { Remove-Item (Join-Path $Dir $Name) -Recurse -Force -ErrorAction SilentlyContinue; Say 'Test VM removed (it ran from a disk image; the USB stick was never involved).' Green; return }
    Get-ChildItem $Dir -Filter *.vmdk -ErrorAction SilentlyContinue | Remove-Item -Force
    Stop-StickHold   # gives the stick's volumes back to Windows
    Get-Disk | Where-Object { $_.BusType -eq 'USB' -and $_.IsOffline } | Set-Disk -IsOffline $false
    foreach ($d in Get-Disk | Where-Object BusType -eq 'USB') {
        Get-Partition -DiskNumber $d.Number | Where-Object { (-not $_.DriveLetter -or $_.DriveLetter -eq [char]0) -and ($_ | Get-Volume).FileSystemLabel -eq 'DONKEYBOX' } |
            Add-PartitionAccessPath -AssignDriveLetter
    }
    Say 'Test VM removed, stick is back online.' Green
    return
}
$free = (Get-PSDrive ($Dir.Substring(0,1))).Free
# a rerun replaces this VM's own SSD disk: count the space it frees
$oldSsd = Join-Path (Join-Path $Dir $Name) 'donkeybox-ssd.vdi'
if (Test-Path $oldSsd) { $free += (Get-Item $oldSsd).Length }
# Only the VM's own disk counts (the stick image already exists), but its peak, not its final size: without macOS it
# peaks near 92 GB (run 26; the cleanup step trims it to 70). 150 GB keeps more than 50 GB free throughout.
$need = if ($Guests -eq 'fake') { 60GB } elseif ($NoMacOS) { 150GB } else { 250GB }   # stand-in guests write almost nothing (Gamma, Dec 31)
if ($free -lt $need) { throw ("Only {0:N0} GB free on {1}: this practice run needs about {2:N0} GB. Free some space first, or leave macOS out (-NoMacOS)." -f ($free/1GB), $Dir.Substring(0,2), ($need/1GB)) }

# ---- 1. VirtualBox needs the CPU's virtualization to itself for nested VMs ----
$hvOn = (Get-CimInstance Win32_ComputerSystem).HypervisorPresent
if ($hvOn) {
    Write-Host @'
Windows' own hypervisor is on (Hyper-V / Memory Integrity / VBS). VirtualBox then runs on top of it and
the nested VMs DonkeyBox builds won't work. To turn it off for the test:
  1. Windows Security > Device security > Core isolation > Memory integrity: Off
  2. bcdedit /set hypervisorlaunchtype off
  3. ThinkPad PRO (Secured-core) also: these DeviceGuard scenarios to 0 (Administrator PowerShell):
       $dg='HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard'
       Set-ItemProperty "$dg\Scenarios\SecureBiometrics" Enabled 0 -Type DWord
       New-Item "$dg\Scenarios\SystemGuard" -Force | Out-Null; Set-ItemProperty "$dg\Scenarios\SystemGuard" Enabled 0 -Type DWord
       Set-ItemProperty $dg EnableVirtualizationBasedSecurity 0 -Type DWord
  4. Reboot, then run this script again (it checks HypervisorPresent).
Undo after testing: Memory integrity On, the values above back to 1, and  bcdedit /set hypervisorlaunchtype auto  then reboot.
'@ -ForegroundColor Yellow
    if ((Read-Host 'Run step 2 now? (you still do step 1 and the reboot) [y/N]') -match '^[Yy]') {
        bcdedit /set hypervisorlaunchtype off | Out-Null; Say 'Done. Turn off Memory integrity, reboot, run again.' Green
        return
    }
    if ((Read-Host 'Already did all of it and still see this? Carry on anyway (nested VMs may be slow or fail) [y/N]') -notmatch '^[Yy]') { return }
}

# ---- 2. This PC's MSDM table (the OEM Windows key) ----
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Fw {
  [DllImport("kernel32.dll")] public static extern uint GetSystemFirmwareTable(uint p, uint id, byte[] buf, uint size);
}
'@
$ACPI = [uint32]0x41435049
$msdm = $null
foreach ($id in [uint32]0x4D44534D, [uint32]0x4D53444D) {
    $n = [Fw]::GetSystemFirmwareTable($ACPI, $id, $null, 0)
    if ($n -gt 0) { $msdm = New-Object byte[] $n; [void][Fw]::GetSystemFirmwareTable($ACPI, $id, $msdm, $n); break }
}
$msdmFile = Join-Path $Dir 'msdm.bin'
if ($msdm -and [Text.Encoding]::ASCII.GetString($msdm, 0, 4) -eq 'MSDM') {
    [IO.File]::WriteAllBytes($msdmFile, $msdm)
    Say "MSDM table saved ($($msdm.Length) bytes). It goes into the VM's firmware, never into the repo." Green
} else {
    Say 'This PC has no MSDM table: the test VM will have no OEM key (DonkeyBox warns and carries on).' Yellow
    $msdmFile = $null
}

# VirtualBox's background helper (VBoxSVC) opens the stick for VirtualBox. One left over from a normal,
# non-admin VirtualBox gets "access denied" on the raw stick, so restart it here when no VM is running.
if ((Get-Process VBoxSVC -ErrorAction SilentlyContinue) -and -not (& $VBox list runningvms)) {
    Stop-Process -Name VBoxSVC, VirtualBox -Force -ErrorAction SilentlyContinue; Start-Sleep 1
    & $VBox list runningvms | Out-Null   # start it again from here at once: a non-admin VBoxManage polling in the background would otherwise get there first (one helper per user, raw stick "access denied")
    Say 'Restarted VirtualBox''s background helper with admin rights.' Green
}

# ---- 3. The stick (or the disk image standing in for it) ----
if ($TargetImage) {
    $TargetImage = [IO.Path]::GetFullPath($TargetImage)
    if (-not (Test-Path $TargetImage)) { throw "No ${TargetImage}: build it with donkeybox.ps1 -TargetImage first." }
    $ErrorActionPreference = 'Continue'; & $VBox closemedium disk $TargetImage 2>$null | Out-Null; $ErrorActionPreference = 'Stop'   # a VM from an earlier run may still hold it
    $di = Get-DiskImage -ImagePath $TargetImage
    if (-not $di.Attached) { $di = Mount-DiskImage -ImagePath $TargetImage -NoDriveLetter -PassThru }
    $num = ($di | Get-Disk).Number
} elseif ($StickDisk -ge 0) { $num = $StickDisk } else {
    $usb = @(Get-Disk | Where-Object BusType -eq 'USB')
    if (-not $usb) { throw 'No USB stick found. Build it with donkeybox.ps1 first (answer N at reboot).' }
    $usb | Format-Table Number, FriendlyName, @{n='GB';e={[int]($_.Size/1GB)}} | Out-Host
    $num = Read-Host "Disk number of the DonkeyBox stick [$($usb[0].Number)]"; if (-not $num) { $num = $usb[0].Number }
}
$stick = Get-Disk -Number $num
if ($stick.IsOffline) { $stick | Set-Disk -IsOffline $false }
$vol = Get-Partition -DiskNumber $num | Get-Volume | Where-Object FileSystemLabel -eq 'DONKEYBOX'
if (-not $vol) {   # an earlier run dismounted it: Windows can't read the label until it has a drive letter again
    $ErrorActionPreference = 'Continue'
    Get-Partition -DiskNumber $num | Where-Object { $_.Type -ne 'Reserved' -and (-not $_.DriveLetter -or $_.DriveLetter -eq [char]0) } |
        ForEach-Object { $_ | Add-PartitionAccessPath -AssignDriveLetter 2>$null }
    $ErrorActionPreference = 'Stop'; Start-Sleep 2
    $vol = Get-Partition -DiskNumber $num | Get-Volume | Where-Object FileSystemLabel -eq 'DONKEYBOX'
}
if (-not $vol) { throw "Disk $num has no DONKEYBOX volume. Unplug the stick, plug it back in, and run this again." }
if (-not $vol.DriveLetter) {   # dismounted by an earlier run: mount it again to write the test settings
    Get-Partition -DiskNumber $num | Where-Object { ($_ | Get-Volume).FileSystemLabel -eq 'DONKEYBOX' } | Add-PartitionAccessPath -AssignDriveLetter
    $vol = Get-Partition -DiskNumber $num | Get-Volume | Where-Object FileSystemLabel -eq 'DONKEYBOX'
}

# A fresh random password per test VM: never in the repo, only on the stick and in $Dir.
$pwFile = Join-Path $Dir 'test-password.txt'
$chars = [char[]]'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
$rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $b = New-Object byte[] 20; $rng.GetBytes($b)
$testPw = -join ($b | ForEach-Object { $chars[$_ % $chars.Length] })
Set-Content -Encoding ascii -Path $pwFile -Value $testPw

# SSH key for hands-off runs: Claude (or you) log in to the VM with it, no password typed.
$sshDir = Join-Path $Dir 'ssh'; $sshKey = Join-Path $sshDir 'id_ed25519'
New-Item -ItemType Directory -Force -Path $sshDir | Out-Null
if (-not (Test-Path $sshKey) -and (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
    Start-Process ssh-keygen -ArgumentList "-q -t ed25519 -N `"`" -C donkeybox-test -f `"$sshKey`"" -Wait -NoNewWindow
}

# Test settings ride on the stick (donkeybox.sh reads <stick>\donkeybox.conf and carries it into the installed Ubuntu).
# Written with Linux line endings: bash chokes on a stray carriage return.
$conf = @'
# Written by test-vm.ps1: practice run inside VirtualBox (8 cores, 32 GB)
WIN_VCPUS=4
WIN_MEM=8G
MAC_VCPUS=4
MAC_MEM=8G
AI_GTT_GIB=4
OLLAMA_MODELS="llama3.2:3b"
# Hands-off: DonkeyBox answers its own questions (refused outside a VM)
TEST_MODE=yes
TEST_USER=beast
'@
$conf = ($conf -replace "`r", '') + "`nTEST_GUESTS=$Guests   # real = the actual installers; fake = tiny stand-ins (minutes)`nMACOS_VERSION=tahoe`n"
if ($NoMacOS) { $conf += "ENABLE_MACOS=no`n" }
if ($SecureBootTest) { $conf += "SB_MOK=yes   # Secure Boot practice run: the blue key screen comes up after the install`n" }
$conf += "TEST_PASSWORD=$testPw`n"
if ($AskMe) { $conf = (($conf -split "`n") -notmatch '^TEST_|^# Hands-off' -replace 'practice run', 'practice run in normal mode') -join "`n" }
if ($KeepConf) { Say "Kept the stick's own donkeybox.conf and boot files (-KeepConf): no practice settings." Green }
else { [IO.File]::WriteAllText("$($vol.DriveLetter):\donkeybox.conf", $conf, (New-Object Text.ASCIIEncoding)) }
# VirtualBox's EFI ignores a custom logo and Ubuntu's boot splash repeats the firmware logo (BGRT):
# tell the stick's Linux not to (bgrt_disable). The installed system gets the same through test mode.
foreach ($cfg in @("$($vol.DriveLetter):\boot\grub\grub.cfg", "$($vol.DriveLetter):\boot\grub\loopback.cfg")) {
    if (-not $KeepConf -and (Test-Path $cfg)) {
        $g = [IO.File]::ReadAllText($cfg)
        if ($g -notmatch 'bgrt_disable') {
            $g = [regex]::Replace($g, '(?m)^(\s*linux\s+\S+)', '$1 bgrt_disable')
            [IO.File]::WriteAllText($cfg, $g, (New-Object Text.ASCIIEncoding))
        }
    }
}
$stickPub = "$($vol.DriveLetter):\donkeybox-test.pub"
if ($AskMe) {
    Remove-Item $stickPub -Force -ErrorAction SilentlyContinue   # left by an earlier hands-off run
    if (-not $KeepConf) { Say 'Practice settings written to the stick (smaller VMs, one small model). Normal mode: DonkeyBox asks its questions in the VM window.' Green }
} else {
    if (Test-Path "$sshKey.pub") { Copy-Item "$sshKey.pub" $stickPub -Force }
    Say 'Test settings written to the stick (smaller VMs, one small model, hands-off test mode).' Green
    Say "Test password (Ubuntu user, LUKS, macOS test user): kept in $pwFile (not shown)." Yellow
}

# Windows must let go of the stick before the VM can own it, without blocking the VM's writes to it.
# Fixed disks can go offline. Removable sticks can't, and "mountvol /p" makes Windows refuse the VM's raw writes
# (VERR_WRITE_ERROR, VM paused at the first write to /cdrom). So a small helper locks and dismounts each stick
# volume, keeps it online, and holds those handles until the VM powers off.
$stickLetters = @(Get-Partition -DiskNumber $num | Where-Object { $_.DriveLetter -and $_.DriveLetter -ne [char]0 } | ForEach-Object { [string]$_.DriveLetter })
if ($TargetImage) {
    Dismount-DiskImage -ImagePath $TargetImage | Out-Null   # VirtualBox opens the image file itself
    Say "Disk image $TargetImage written and detached for the VM." Green
} elseif (($stick.IsRemovable -or $stick.BusType -eq 'USB') -and $stickLetters.Count -gt 0) {
    Stop-StickHold
    $ready = Join-Path $Dir 'hold-stick.ready'; Remove-Item $ready -Force -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText($HoldScript, $HoldCode, (New-Object Text.ASCIIEncoding))
    # PS 5.1 joins -ArgumentList with plain spaces: quote every path ("C:\Program Files\..." would arrive as "C:\Program").
    function Q([string]$v) { '"' + $v + '"' }
    Start-Process powershell -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Q $HoldScript),
        '-VBox', (Q $VBox), '-Name', (Q $Name), '-Ready', (Q $ready), '-Letters', ($stickLetters -join ','))
    $t = 0; while (-not (Test-Path $ready) -and $t -lt 60) { Start-Sleep 1; $t++ }
    $msg = if (Test-Path $ready) { Get-Content $ready -Raw } else { 'no answer' }
    if ($msg -notmatch '^ok') { throw "Couldn't take the stick away from Windows: $msg (close Explorer windows on the stick and try again)" }
    Say 'Stick volumes locked for the VM (Windows gets them back when the VM powers off, or with -Remove).' Green
} else {
    try { $stick | Set-Disk -IsOffline $true } catch { }
}
# The old VM goes first: it still holds the old stick.vmdk, which Drop-Medium could not unregister while attached.
if (& $VBox list vms | Select-String "`"$Name`"") { $ErrorActionPreference = 'Continue'; & $VBox controlvm $Name poweroff 2>$null | Out-Null; Start-Sleep 2; $ErrorActionPreference = 'Stop'; Detach-Cache; VBM unregistervm $Name --delete | Out-Null }
$rawVmdk = Join-Path $Dir 'stick.vmdk'
if ($TargetImage) { $rawVmdk = $TargetImage }   # the shared stick.vmdk stays: another test VM may run from the stick
else { Drop-Medium $rawVmdk; VBM createmedium disk --filename $rawVmdk --format VMDK --variant RawDisk --property "RawDrive=\\.\PhysicalDrive$num" | Out-Null }

# ---- 4. The fake laptop ----
# Sound is AC97, not HDA: with the HDA sound chip and the guest desktop running, most
# 18 GB copies inside the VM came out with a few bytes changed (2026-12-17: HDA 4 of 25 clean with the desktop up,
# 5 of 5 clean with sound off, 5 of 5 clean with AC97). That damaged the macOS installer in run 24.
# VirtualBox bug: https://github.com/VirtualBox/virtualbox/issues/1057 (DonkeyBox: https://github.com/xegio/donkeybox/issues/1)
$vmDir = Join-Path $Dir $Name   # a folder left by a VM that's no longer registered blocks createvm
if (Test-Path $vmDir) { $old = "$vmDir.old-$(Get-Date -Format yyyyMMdd-HHmmss)"; Rename-Item $vmDir $old; Say "Moved the old VM folder to $old" Yellow }
VBM createvm --name $Name --ostype Ubuntu_64 --basefolder $Dir --register | Out-Null
if ($TargetImage) { Set-Content (Join-Path $vmDir 'from-image.txt') $TargetImage }   # -Remove: leave the USB stick's things alone
VBM modifyvm $Name --firmware efi --memory ($MemoryGB * 1024) --cpus 8 --nested-hw-virt $(if ($NoNested) { 'off' } else { 'on' }) --ioapic on `
    --graphicscontroller vboxvga --vram 128 --nic1 nat --audio-enabled on --audio-out on --audio-controller ac97 --audio-codec ad1980 --audio-driver dsound `
    --usb-xhci on --mouse usbtablet --tpm-type 2.0 --clipboard-mode bidirectional `
    --natpf1 'dashboard,tcp,,8080,,8080' --natpf1 'webui,tcp,,3000,,3000' --natpf1 'ssh,tcp,,2222,,22'
if ($Offline) { VBM modifyvm $Name --cable-connected1 off; Say 'Network cable unplugged: the install runs from the stick alone.' Green }
if ($SerialLog) {   # COM1 -> log file (every DonkeyBox line, through every reboot); COM2 <- the host's "continue"
    $SerialLog = [IO.Path]::GetFullPath($SerialLog); New-Item -ItemType Directory -Force -Path (Split-Path $SerialLog) | Out-Null
    VBM modifyvm $Name --uart1 0x3F8 4 --uart-mode1 file $SerialLog
    VBM modifyvm $Name --uart2 0x2F8 3 --uart-mode2 server '\\.\pipe\donkeybox-com2'
    Say "Serial log: $SerialLog   (host answers on \\.\pipe\donkeybox-com2)" Green
}
# No VirtualBox splash: nothing of VirtualBox shows in screenshots or the recording.
VBM modifyvm $Name --bios-logo-fade-in off --bios-logo-fade-out off --bios-logo-display-time 0
# Ubuntu's boot splash still shows the firmware's logo (BGRT): make that logo plain black.
# VirtualBox wants an uncompressed 256-colour BMP, at most 640x480.
$logo = Join-Path $Dir 'black-logo.bmp'
if (-not (Test-Path $logo)) {
    $w = 640; $h = 480; $pal = 256 * 4; $off = 14 + 40 + $pal; $size = $off + $w * $h
    $b = New-Object byte[] $size
    $b[0] = 0x42; $b[1] = 0x4D
    [BitConverter]::GetBytes([int]$size).CopyTo($b, 2); [BitConverter]::GetBytes([int]$off).CopyTo($b, 10)
    [BitConverter]::GetBytes([int]40).CopyTo($b, 14); [BitConverter]::GetBytes([int]$w).CopyTo($b, 18)
    [BitConverter]::GetBytes([int]$h).CopyTo($b, 22); [BitConverter]::GetBytes([int16]1).CopyTo($b, 26)
    [BitConverter]::GetBytes([int16]8).CopyTo($b, 28); [BitConverter]::GetBytes([int]($w * $h)).CopyTo($b, 34)
    [BitConverter]::GetBytes([int]256).CopyTo($b, 46)   # palette all zeros = black, pixels all index 0
    [IO.File]::WriteAllBytes($logo, $b)
}
VBM modifyvm $Name --bios-logo-image-path $logo
if ($Record) {
    $screens = Join-Path (Split-Path $Dir) 'screens'; New-Item -ItemType Directory -Force -Path $screens | Out-Null
    $video = Join-Path $screens ("run-{0}.webm" -f (Get-Date -Format yyyyMMdd-HHmm))
    VBM modifyvm $Name --recording on --recording-screens 0 --recording-file $video `
        --recording-video-res 1920x1080 --recording-video-fps 15 --recording-video-rate 2048
    Say "Recording the VM's screen to $video (stops when the VM powers off)." Green
}
$ssd = Join-Path $Dir "$Name\donkeybox-ssd.vdi"
Drop-Medium $ssd
VBM createmedium disk --filename $ssd --size 4194304 --format VDI --variant Standard | Out-Null   # 4 TB, sparse
# The stick sits on SATA: VirtualBox's EFI boots from that reliably (the live session sees it as /dev/sda).
VBM storagectl $Name --name SATA --add sata --controller IntelAhci --portcount 4 --hostiocache on
# The SSD too (port 2), not VirtualBox's NVMe: with NVMe the practice VM corrupted 4 bytes of big files in memory now and then.
VBM storageattach $Name --storagectl SATA --port 2 --device 0 --type hdd --medium $ssd --nonrotational on --discard on   # TRIM inside the VM shrinks the disk file
VBM storageattach $Name --storagectl SATA --port 0 --device 0 --type hdd --medium $rawVmdk
if (-not (Test-Path $Cache)) { VBM createmedium disk --filename $Cache --size 65536 --format VDI --variant Standard | Out-Null }   # exactly 64 GiB: DonkeyBox formats it as DBXCACHE
VBM storageattach $Name --storagectl SATA --port 1 --device 0 --type hdd --medium $Cache --nonrotational on
if ($SecureBootTest) {   # a blank "old drive" for the Copy-from-old-drive rehearsal (guest-stage.sh olddrive formats it NTFS)
    $old = Join-Path $Dir "$Name\old-drive.vdi"; Drop-Medium $old
    VBM createmedium disk --filename $old --size 1024 --format VDI | Out-Null
    VBM storageattach $Name --storagectl SATA --port 3 --device 0 --type hdd --medium $old
}

# Firmware: your MSDM table + this PC's Lenovo identity.
if ($msdmFile) { VBM setextradata $Name 'VBoxInternal/Devices/acpi/0/Config/CustomTable0' $msdmFile }
$cs = Get-CimInstance Win32_ComputerSystemProduct; $bios = Get-CimInstance Win32_BIOS
$dmi = 'VBoxInternal/Devices/efi/0/Config'
VBM setextradata $Name "$dmi/DmiSystemVendor"  $cs.Vendor
VBM setextradata $Name "$dmi/DmiSystemProduct" $cs.Name
VBM setextradata $Name "$dmi/DmiSystemVersion" $cs.Version
VBM setextradata $Name "$dmi/DmiBIOSVendor"    $bios.Manufacturer
Say "VM '$Name' ready: 8 cores, $MemoryGB GB, 4 TB sparse SSD (SATA), 64 GB download cache, nested virtualization, your stick, your key table." Green

VBM startvm $Name | Out-Null
Say 'Started. If the stick does not boot, press Esc at the VirtualBox logo > Boot Manager > the USB disk.' Yellow
Say 'Live dashboard (with the full log): http://localhost:8080 on this PC, or http://<this-PC-IP>:8080 from your phone.' Green
Say 'DonkeyBox starts by itself in the live session (if not: test-vm.ps1 -Kick, or a terminal: sudo /cdrom/donkeybox/scripts/donkeybox.sh).' Yellow
Say "SSH once DonkeyBox has started:  ssh -i `"$sshKey`" -p 2222 ubuntu@127.0.0.1   (installed system: beast@127.0.0.1)" Yellow
Say "When you're done testing, remove it with the -Remove command in the README (and undo the hypervisor change)." Yellow
