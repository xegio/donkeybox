# Ubuntu 24.04 install guide: ThinkPad P14s Gen 6 with Windows and macOS VMs


This guide takes the empty 4TB Crucial P310 in a ThinkPad P14s Gen 6 (Ryzen AI 7 PRO 350) to Ubuntu 24.04 LTS with full-disk encryption, hosting a Windows 11 VM and a macOS Sequoia VM.

## 1. Downloads and checksum verification

Use Ubuntu 24.04.5.1 LTS desktop, the current and final 24.04 point release, because its HWE kernel is Linux 7.0 and supports the Zen 5 chip and Radeon 860M well. The desktop ISO was rebuilt as 24.04.5.1 after the original 24.04.5 installer crashed on the Extended install option, so do not use an older copy of the 24.04.5 desktop ISO ([announcement](https://discourse.ubuntu.com/t/ubuntu-24-04-5-lts-released/87608), [kernel details](https://phoronix.com/news/Ubuntu-24.04.5-LTS)). Lenovo's P14s Gen 6 AMD is also [Ubuntu certified](https://ubuntu.com/certified/platforms/15330) for 24.04 LTS.

| Item | Where from | Used for |
| --- | --- | --- |
| Ubuntu 24.04.5.1 desktop ISO, plus SHA256SUMS and SHA256SUMS.gpg | [releases.ubuntu.com/noble](https://releases.ubuntu.com/noble/) | Host OS |
| Windows 11 x64 ISO | You already have it | Windows VM |
| virtio-win ISO (stable) | [fedorapeople.org virtio-win](https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso) | Windows VM drivers |
| macOS Sequoia installer | Fetched on the laptop by OSX-KVM (section 7), or copied from the MacBook Air | macOS VM |
| A USB stick, 8 GB or larger | Any | Installer media |

Verify the Ubuntu ISO on any Linux or Mac machine (on the MacBook Air use `shasum -a 256` in place of `sha256sum`). Put all three files in one folder first.

```bash
cd ~/Downloads
# 1. Check the ISO against the checksum list
sha256sum -c SHA256SUMS 2>&1 | grep desktop-amd64
# expect: ubuntu-24.04.5.1-desktop-amd64.iso: OK

# 2. Check that the checksum list itself is signed by Ubuntu
gpg --keyid-format long --verify SHA256SUMS.gpg SHA256SUMS
# on first use, import the signing key if gpg reports it missing:
gpg --keyserver hkps://keyserver.ubuntu.com --recv-keys 0x46181433FBB75451 0xD94AA3F0EFE21092
```

The `gpg` output must say `Good signature from "Ubuntu CD Image Automatic Signing Key"`. A warning that the key is not certified is normal. Compare the key fingerprints with the ones on Ubuntu's [verify guide](https://ubuntu.com/tutorials/how-to-verify-ubuntu).

For the Windows ISO, compare its SHA-256 (`sha256sum Win11*.iso`) with the value on Microsoft's download page or in your Visual Studio subscription listing. For virtio-win, the page lists the current version; note it and keep the file.

## 2. Create the boot USB

Write the verified ISO to the USB stick from the MacBook Air or any other machine. This erases the stick.

**On macOS** (the stick is usually `/dev/disk4`; confirm with `diskutil list` and never guess):

```bash
diskutil list
diskutil unmountDisk /dev/disk4
sudo dd if=~/Downloads/ubuntu-24.04.5.1-desktop-amd64.iso of=/dev/rdisk4 bs=4m status=progress
diskutil eject /dev/disk4
```

**On Linux** (`lsblk` to find the device, for example `/dev/sdb`):

```bash
sudo dd if=ubuntu-24.04.5.1-desktop-amd64.iso of=/dev/sdb bs=4M status=progress conv=fsync
```

BalenaEtcher also works on both systems if you prefer a GUI.

**BIOS settings on the ThinkPad** (press F1 at the Lenovo logo for setup, F12 for the one-time boot menu):

1. Update the BIOS first if the machine is still on its factory version. Easiest is from Windows or via Lenovo Vantage before the disk swap, otherwise later through `fwupd` (section 4).
2. Confirm SVM Mode (AMD virtualization) is Enabled under Security, Virtualization. It is normally on by default; the VMs need it.
3. Leave Secure Boot enabled. Ubuntu supports it, and it keeps the encrypted-boot chain trustworthy. If a later driver install complains, you can revisit this. (This is for the by-hand setup in this guide. For the DonkeyBox installer, turn Secure Boot off before you start: its boot picker's Windows and macOS entries aren't signed yet.)
4. Set a supervisor password if you want to protect these settings.
5. Insert the USB and choose it from the F12 menu.

## 3. Install Ubuntu with LUKS encryption on the 4TB drive

Use the installer's guided encryption (LVM on LUKS2) and then carve out a dedicated volume for VM disks. LVM keeps the layout flexible: you can grow or shrink root and VM storage later without repartitioning the encrypted container.

| Part | Size | Format | Encrypted |
| --- | --- | --- | --- |
| EFI System Partition (`/boot/efi`) | 1 GB | FAT32 | No |
| `/boot` | 2 GB | ext4 | No |
| LUKS2 container, holding one LVM volume group `vg0` | rest of drive (about 3.6 TiB) | LUKS2 | Yes |
| LV `root` (`/`) | 300 GB to start | ext4 | Yes, inside LUKS |
| LV `vmstore` (`/var/lib/libvirt/images`) | 2.5 TB, created after install | XFS or ext4 | Yes, inside LUKS |
| Unallocated space in `vg0` | about 800 GB | none | Reserved for LVM snapshots and growth |

The unallocated space matters: LVM snapshots need free extents in the volume group.

**Installer steps**

1. Boot the USB, choose **Try or Install Ubuntu**, then pick language and keyboard. Connect to Wi-Fi if the installer asks.
2. Choose **Install Ubuntu**, then the **Default selection** (or Extended if you want office apps). Tick **Install third-party software for graphics and Wi-Fi hardware**.
3. At disk setup choose **Erase disk and install Ubuntu**, then **Advanced features**, then **Use LVM and encryption** (not the experimental TPM-backed option). Select the Crucial P310.
4. Set a strong passphrase and write it on paper kept somewhere safe. Also tick **Save the recovery key to a file** if offered. Losing this passphrase means losing every VM.
5. Review the summary screen, finish the install, and reboot with the USB removed.
6. First boot asks for the LUKS passphrase, then the user login.

The guided installer's exact partition sizes vary by release. After install, check what you got with `lsblk` and `sudo vgs; sudo lvs`.

**Resize root and create the VM volume**

Check the root volume's size with \`sudo lvs\`. If the installer made it much larger than 300 GB, shrink it before you store anything: ext4 cannot be shrunk while mounted, so boot the Ubuntu USB in Try mode and run the following. I could not confirm the installer's default root size for a 4TB drive, so treat 300 GB as a target, not a promise.

```bash
# From the Ubuntu USB in Try mode, with the volume unlocked:
sudo cryptsetup open /dev/nvme0n1p3 cryptroot
sudo vgchange -ay
sudo e2fsck -f /dev/vg0/root
sudo lvreduce --resizefs -L 300G /dev/vg0/root
```

Volume group and partition names differ between installs, so run `lsblk` and `sudo lvs` first and adapt. Then, booted normally:

```bash
sudo lvcreate -L 2.5T -n vmstore vg0
sudo mkfs.xfs /dev/vg0/vmstore
sudo mkdir -p /var/lib/libvirt/images
echo '/dev/vg0/vmstore /var/lib/libvirt/images xfs defaults,noatime 0 2' | sudo tee -a /etc/fstab
sudo mount -a
```

If the volume group has a different name, replace `vg0`. Do this before creating any VMs (section 5).

## 4. Post-install: updates, firmware, graphics, suspend and Wi-Fi

**Update everything and confirm the kernel**

```bash
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y linux-generic-hwe-24.04   # no-op if already installed
sudo reboot
uname -r        # expect a 7.0.x kernel on 24.04.5
```

**Firmware**

```bash
sudo fwupdmgr refresh --force
sudo fwupdmgr get-updates
sudo fwupdmgr update
```

This delivers ThinkPad BIOS/UEFI and Embedded Controller updates from the Linux Vendor Firmware Service where Lenovo publishes them. If a BIOS version shows on [Lenovo support](https://support.lenovo.com) but not in fwupd, apply it from the Lenovo bootable ISO or Windows.

**AMD graphics (Radeon 860M)**

The open-source `amdgpu` driver and Mesa ship with Ubuntu; do not install AMD's proprietary packages. Check it is active:

```bash
lspci -nnk | grep -A3 -i 'vga'      # Kernel driver in use: amdgpu
sudo apt install -y mesa-utils vulkan-tools radeontop
glxinfo -B | grep -i 'renderer'      # AMD Radeon 860M
vulkaninfo --summary | head -20
```

If the screen flickers or freezes, first update the kernel and `linux-firmware` (`sudo apt install --reinstall linux-firmware`) before trying kernel parameters.

**Suspend check**

AMD laptops of this generation use s2idle (modern standby), not S3.

```bash
cat /sys/power/mem_sleep       # expect: [s2idle]
sudo apt install -y linux-tools-generic
sudo journalctl -b -k | grep -i -E 'amd_pmc|s2idle|suspend'
systemctl suspend              # close the lid for a minute, reopen
```

Pass criteria: the laptop wakes with the screen, keyboard, Wi-Fi and external display working, and `sudo journalctl -b -1 | grep -i 'PM:'` shows no errors. Test again after unplugging power, and leave it suspended for an hour on battery to check drain (a few percent per hour is healthy). If s2idle misbehaves, the firmware's Sleep State setting under Config, Power in the BIOS is the first place to look. I found no reports specific to this model, so these are standard checks, not known fixes.

**Wi-Fi and Bluetooth check**

Lenovo's certification lists a MediaTek wireless card (PCI ID `14c3:7925`, the MT7925), which the in-kernel `mt7925e` driver supports on recent kernels.

```bash
lspci -nnk | grep -A3 -i network    # Kernel driver in use: mt7925e
nmcli device wifi list
sudo dmesg | grep -i -E 'mt79|firmware'
```

Test in this order: connect to 2.4 GHz and 5 GHz networks, run a speed test, suspend and resume, then check Wi-Fi again. Also test Bluetooth pairing, the fingerprint reader (Settings, Users), the webcam, speakers and microphone, and an external monitor over USB-C and HDMI. If Wi-Fi drops after resume, `sudo modprobe -r mt7925e && sudo modprobe mt7925e` is a quick workaround to report back.

**Housekeeping**

```bash
sudo apt install -y build-essential git curl tlp-rdw htop btop smartmontools nvme-cli
sudo smartctl -a /dev/nvme0n1 | head -30   # baseline health of the new drive
sudo systemctl enable --now fstrim.timer    # weekly TRIM
```

TRIM through LUKS is off by default for security; if you want it, add `discard` to the LUKS entry in `/etc/crypttab` and run `sudo update-initramfs -u`. This leaks which blocks are free, so skip it if you prefer maximum secrecy.

## 5. KVM and libvirt setup

```bash
# Confirm AMD-V is on and KVM is usable
egrep -c '(svm|vmx)' /proc/cpuinfo        # greater than 0
sudo apt install -y cpu-checker && kvm-ok  # "KVM acceleration can be used"

# Install the stack
sudo apt install -y qemu-system-x86 libvirt-daemon-system libvirt-clients \
  virt-manager virtinst ovmf swtpm swtpm-tools bridge-utils dnsmasq-base \
  libguestfs-tools qemu-utils

# Let your user manage VMs without sudo, then log out and back in
sudo usermod -aG libvirt,kvm $USER

# Check
sudo systemctl enable --now libvirtd
virsh -c qemu:///system list --all
virsh -c qemu:///system net-autostart default && virsh -c qemu:///system net-start default
```

Open **virt-manager** and confirm that the connection **QEMU/KVM** (system) is listed and connected. The default NAT network (`virbr0`) gives VMs internet access, and the VM disk volume from section 3 is already mounted at `/var/lib/libvirt/images`, which is virt-manager's default storage pool.

Two habits that help: use the **system** connection (`qemu:///system`) for everything here, since the TPM, UEFI and snapshot features below work most reliably there; and keep an eye on RAM, because the machine's memory is shared between Ubuntu and whichever VMs run at once. Give Windows 8 to 16 GB and macOS 8 GB, and avoid running both with large allocations together unless the machine has the RAM for it.

## 6. Windows 11 VM with virtio drivers and a virtual TPM

Windows 11 requires UEFI, Secure Boot and TPM 2.0. libvirt provides all three through OVMF and `swtpm`, both installed in section 5.

**Put the files in place**

```bash
sudo mkdir -p /var/lib/libvirt/isos
sudo cp ~/Downloads/Win11*.iso /var/lib/libvirt/isos/win11.iso
sudo wget -O /var/lib/libvirt/isos/virtio-win.iso \
  https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso
```

**Create the VM with virt-install** (one command, repeatable, and every choice is visible):

```bash
sudo virt-install \
  --connect qemu:///system \
  --name win11 \
  --osinfo win11 \
  --vcpus 8 --cpu host-passthrough \
  --memory 16384 \
  --machine q35 \
  --boot uefi,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes,firmware.feature1.name=enrolled-keys,firmware.feature1.enabled=yes \
  --tpm backend.type=emulator,backend.version=2.0,model=tpm-crb \
  --disk path=/var/lib/libvirt/images/win11.qcow2,size=200,bus=virtio,cache=none,discard=unmap \
  --disk path=/var/lib/libvirt/isos/win11.iso,device=cdrom,bus=sata \
  --disk path=/var/lib/libvirt/isos/virtio-win.iso,device=cdrom,bus=sata \
  --network network=default,model=virtio \
  --graphics spice --video qxl \
  --channel spicevmc \
  --sound ich9
```

If `--boot` rejects the firmware feature syntax on your libvirt version, create the VM in virt-manager instead: tick **Customize configuration before install**, then in Overview set **Chipset Q35** and **Firmware UEFI x86\_64: OVMF\_CODE\_4M.ms.fd** (the Secure Boot variant with Microsoft keys), and use **Add Hardware, TPM** with type Emulated, model CRB, version 2.0.

**Install Windows**

1. Start the VM and press a key at the "Press any key to boot from CD" prompt.
2. On the disk selection screen the virtio disk is invisible. Choose **Load driver, Browse**, open the virtio-win CD, then `amd64\w11`, and install the **Red Hat VirtIO SCSI / Storage controller** driver (`viostor`). The disk then appears.
3. Finish setup. If Windows insists on an internet connection and the network driver is not yet installed, press Shift+F10, run `OOBE\BYPASSNRO`, and continue with "I don't have internet".
4. After first login, open the virtio-win CD in File Explorer and run **virtio-win-guest-tools.exe**. It installs the network, balloon, serial and display drivers and the SPICE guest agent, which gives you shared clipboard and automatic resolution.
5. Shut down, remove both CD drives in virt-manager (Details, SATA CDROM, Remove), and boot again.

**Verify** inside Windows: `tpm.msc` shows "TPM 2.0", `msinfo32` shows Secure Boot State On and BIOS Mode UEFI, and Device Manager has no yellow marks.

**Licensing and activation.** A Windows 11 install in a VM needs its own licence; a retail or Microsoft account digital licence can be reactivated after hardware changes, but an OEM licence from another machine usually cannot. Check yours before you rely on it.

**Performance notes**

- Leave `cache=none` and `discard=unmap` on the disk so the qcow2 file stays thin and trims.
- Give Windows about half the CPU threads; the AI 7 PRO 350 has 8 cores and 16 threads.
- Share files with the host through a SPICE folder or `virtiofs`, which needs the **WinFsp** installer and the virtio-win guest tools' VirtIO FS service. Network shares via Samba are an easier alternative.
- 3D acceleration for the VM through virtio-gpu is not practical for Windows guests here; for GPU-heavy Windows work, dual boot would be needed. For office, browsers and development the default QXL display is fine.

## 7. macOS Sequoia VM with OSX-KVM on AMD

**Licence caveat.** Apple's macOS licence only permits running macOS on Apple-branded hardware, so a macOS VM on a ThinkPad is a grey area at best and unsupported by Apple. The OSX-KVM project itself says it is not legal advice and that you must read and accept the Apple EULA ([README](https://github.com/kholia/OSX-KVM)). Use this VM for personal experiments, not for client or commercial work, and expect no iCloud-grade stability: Apple services can refuse unrecognised hardware, and updates can break the VM.

**Expectations on this machine.** Modern Ryzen CPUs work with OSX-KVM, and the project ships an AMD-specific KVM config; AVX2 is required, which Zen 5 has. There is no GPU acceleration, so the display is slow and macOS will feel sluggish compared with real hardware. One third-party report says macOS 15.4 and later caused install problems with a different tool, so if the newest Sequoia build fails, try the installer a few point releases back. I found no confirmed write-up of Sequoia on this exact laptop, so treat this as a best-effort path.

**1. Host preparation**

```bash
sudo apt install -y qemu-system-x86 uml-utilities virt-manager git wget \
  libguestfs-tools p7zip-full make dmg2img tesseract-ocr tesseract-ocr-eng \
  genisoimage vim net-tools screen

git clone --depth 1 --recursive https://github.com/kholia/OSX-KVM.git ~/OSX-KVM
cd ~/OSX-KVM

# KVM must ignore unknown MSR accesses; the AMD config makes it permanent
sudo modprobe kvm
echo 1 | sudo tee /sys/module/kvm/parameters/ignore_msrs
sudo cp kvm_amd.conf /etc/modprobe.d/kvm.conf
```

**2. Get Sequoia.** Run the fetch script, choose **Sequoia (15)** from the menu, and wait for `BaseSystem.dmg` to appear. Alternatively, copy the installer you are downloading on the MacBook Air and convert that instead.

```bash
./fetch-macOS-v2.py
dmg2img -i BaseSystem.dmg BaseSystem.img
```

**3. Create the disk** on the VM volume, then link it where the boot script expects it:

```bash
sudo mkdir -p /var/lib/libvirt/images/osx && sudo chown $USER /var/lib/libvirt/images/osx
qemu-img create -f qcow2 /var/lib/libvirt/images/osx/mac_hdd_ng.img 256G
ln -sf /var/lib/libvirt/images/osx/mac_hdd_ng.img ~/OSX-KVM/mac_hdd_ng.img
```

**4. Boot and install.** Edit `OpenCore-Boot.sh` to taste (the `-m` memory value and the `-smp` CPU count; 8 GB and 4 cores is a good start), then run it:

```bash
./OpenCore-Boot.sh
```

In the OpenCore menu pick **macOS Base System**, open **Disk Utility**, erase the 256 GB QEMU disk as **APFS** (name it `Macintosh HD`), quit Disk Utility, and choose **Reinstall macOS**. The installer reboots several times; each time choose the entry named after the install, not the base system. It takes 30 to 60 minutes.

**5. After install**

- Boot with the same script and finish the Setup Assistant. Skip the Apple ID at first.
- Set the resolution under OpenCore's boot-time config if the display is small (the README explains editing `config.plist` through the OpenCore tools).
- Take a copy of the disk now: `cp --sparse=always /var/lib/libvirt/images/osx/mac_hdd_ng.img /var/lib/libvirt/images/osx/mac_clean.img`. Section 8 uses this as your restore point.
- To manage it in virt-manager, the repo includes `macOS-libvirt-Catalina.xml` as a starting point; the plain boot script is simpler and is the supported route.
- Before signing in to Apple services, check the project's notes on generating your own serial and SMBIOS identity (it ships with shared defaults), since signing in with the defaults can get an Apple ID flagged.

## 8. Snapshot and backup plan

Keep two separate layers: quick restore points on the same drive for "I broke the VM", and real backups on other media for "the laptop is gone". Snapshots on the same drive are not backups.

| What | How | When | Kept where |
| --- | --- | --- | --- |
| VM restore point (Windows, macOS) | Shut the VM down, then a reflink copy of its disk, NVRAM and TPM state | Before Windows feature updates, driver changes, big installs | Same drive, `/var/lib/libvirt/snapshots` |
| Host root restore point | LVM snapshot of `root` | Before a distro upgrade or kernel change | Free space in `vg0` |
| Home folder and VM files | `restic` or `borg` encrypted backup | Weekly, and after setup is finished | External USB SSD |
| Off-site copy | The same repository synced to cloud storage or a second drive elsewhere | Monthly | Off-site |
| LUKS header and recovery key | `cryptsetup luksHeaderBackup`, passphrase on paper | Once, after install | Offline, not on the laptop |

**VM restore points.** XFS supports instant, space-sharing copies (`reflink`), so a snapshot costs almost nothing until the VM diverges. Libvirt's built-in snapshots are fiddly with UEFI plus a virtual TPM, so use this routine instead:

```bash
sudo mkdir -p /var/lib/libvirt/snapshots/win11-clean
virsh -c qemu:///system shutdown win11     # wait until `virsh list --all` shows it shut off
sudo cp --reflink=always /var/lib/libvirt/images/win11.qcow2 /var/lib/libvirt/snapshots/win11-clean/
sudo cp --reflink=auto /var/lib/libvirt/qemu/nvram/win11_VARS.fd /var/lib/libvirt/snapshots/win11-clean/
sudo cp -a /var/lib/libvirt/swtpm/$(virsh -c qemu:///system domuuid win11) /var/lib/libvirt/snapshots/win11-clean/swtpm
virsh -c qemu:///system dumpxml win11 | sudo tee /var/lib/libvirt/snapshots/win11-clean/win11.xml >/dev/null
```

The NVRAM filename can differ (`ls /var/lib/libvirt/qemu/nvram/`). To roll back, shut the VM down and copy the same files back in place. Do the same for the macOS disk (`mac_hdd_ng.img`), which only needs the one file. Take the first set right after each OS is fully installed and updated, and name later ones by date.

Note: reflink copies share blocks only inside one XFS filesystem, and `vmstore` is mounted at `/var/lib/libvirt/images`. Create the real folder there and link it, once, before the first snapshot: `sudo mkdir -p /var/lib/libvirt/images/snapshots && sudo ln -s /var/lib/libvirt/images/snapshots /var/lib/libvirt/snapshots`. Replace `--reflink=auto` with a plain copy for the NVRAM and TPM files, which are on the root volume and tiny. Delete old restore points to reclaim space.

**Host snapshot with LVM**

```bash
sudo lvcreate -s -L 40G -n root_snap vg0/root   # before risky changes
# ...if all is well afterwards:
sudo lvremove vg0/root_snap
# ...to roll back (merges on next boot):
sudo lvconvert --merge vg0/root_snap && sudo reboot
```

Remove snapshots when you are done; a full snapshot invalidates itself and slows the volume down.

**Encrypted backups with restic** (an external USB SSD, formatted ext4 with LUKS or backed up through restic's own encryption):

```bash
sudo apt install -y restic
restic init --repo /media/$USER/BACKUP/restic
restic -r /media/$USER/BACKUP/restic backup ~ --exclude ~/.cache
# VM disks: back up the restore-point folders, not the running VMs
sudo restic -r /media/$USER/BACKUP/restic backup /var/lib/libvirt/snapshots
restic -r /media/$USER/BACKUP/restic forget --keep-weekly 8 --keep-monthly 6 --prune
```

**LUKS header backup**

```bash
sudo cryptsetup luksHeaderBackup /dev/nvme0n1p3 --header-backup-file ~/luks-header.img
# move the file to the USB backup drive, then securely delete the local copy
```

Finally, test a restore once: pick a file, restore it to a temporary folder, and boot a VM from a restore-point copy. A backup that has never been restored is a guess.

## Sources

- [Ubuntu 24.04.5 LTS released (and 24.04.5.1 desktop rebuild)](https://discourse.ubuntu.com/t/ubuntu-24-04-5-lts-released/87608)
- [Ubuntu 24.04.5 LTS with Linux 7.0 HWE stack, Phoronix](https://phoronix.com/news/Ubuntu-24.04.5-LTS)
- [Ubuntu certified hardware: ThinkPad P14s Gen 6 AMD](https://ubuntu.com/certified/platforms/15330)
- [Ubuntu releases: noble](https://releases.ubuntu.com/noble/)
- [OSX-KVM README](https://github.com/kholia/OSX-KVM)
- [virtio-win direct downloads](https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso)

Steps for libvirt, swtpm, LVM, restic and the Windows install come from standard upstream usage and were not re-checked page by page; the Ubuntu, hardware-certification and OSX-KVM facts were checked on the as-of date.
