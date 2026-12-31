# Launcher-VM boot design (ThinkPad P14s Gen 6 AMD)

> **Read this as the original design (Dec 7), not as what was built.** The code differs: the boot picker is rEFInd
> with Ubuntu's shim and signed GRUB (not systemd-boot and signed UKIs), the TPM unlock uses PCR 7 only (not 7 + 11),
> the VM lock is a lock file, and the VMs never see the exchange partition. Secure Boot is still off, so the threat
> model below is a goal, not today's state. Current state: [ROADMAP-AND-DECISIONS.md](ROADMAP-AND-DECISIONS.md).

Hardware: AMD Ryzen AI 7 PRO 350 (8 cores / 16 threads, 4 Zen 5 + 4 Zen 5c), Radeon 860M integrated only (no discrete GPU), 64 GB DDR5-5600 (2 x 32 GB), Crucial P310 4 TB NVMe in the single M.2 slot, replacing the stock 1 TB Opal SSD (confirmed). Windows is reinstalled fresh as a VM, 14" 2.8K OLED touch 120 Hz, MediaTek MT7925 Wi-Fi 7. Shipped with Windows 11 Pro (OEM licence).

Status: design only, nothing installed yet. Windows and macOS are never on bare metal; both are always QEMU/KVM guests, so there is no hardware-change or reactivation issue between "ways" to start them.

## Recommendation in one table
| Question | Decision |
|---|---|
| Launcher distro | Ubuntu 24.04 minimal, built with mmdebstrap into a read-only squashfs. One image serves both Windows and macOS entries. |
| Boot manager | systemd-boot on the ESP. Entries: Ubuntu (chainload its GRUB), Windows launcher, macOS launcher. |
| Launcher login | None. No getty, no SSH, no shell on any console. The VM is the only thing on screen. |
| VM disks | One LUKS2 volume per VM, separate from every Linux. Key slots: TPM (launcher), keyfile (Ubuntu), recovery passphrase. Windows can add BitLocker inside the guest. |
| Ubuntu partition | LUKS2 with a passphrase. The launcher never has the key and never mounts it. |
| Desktop access | Default (b): run the same QEMU definition directly from Ubuntu. Keep (a) nested launcher as an optional mode. |
| Exchange | exFAT, shared to guests through virtiofs or a second virtio disk, mounted nosuid,nodev,noexec on the launcher side. |

## Isolation: three sterile Linux layers
The launcher is not encrypted and holds no VM data, so nothing about it is ever unlocked or mounted to reach a VM.
- **Launcher partitions (A/B):** signed, read-only squashfs. No secrets, no writable state. Ubuntu never mounts them.
- **Each VM volume:** its own LUKS2 container, holding only that VM: LVM inside with a raw `disk` LV and a small `state` LV (OVMF vars, swtpm TPM state, QEMU definition, SMBIOS UUID). No OS files from any Linux.
- **Ubuntu:** its own LUKS2 container with a passphrase.

Who can open what:
| | Launcher | Windows volume | macOS volume | Ubuntu |
|---|---|---|---|---|
| Launcher | n/a (read-only) | TPM slot, only when the signed launcher UKI booted | same | no key |
| Ubuntu desktop | never mounts it | keyfile stored inside encrypted Ubuntu | same | passphrase |
| Windows / macOS guest | invisible | sees only its own raw disk | invisible | invisible |

So from Ubuntu you open just `/dev/…windows` with Ubuntu's keyfile, run the same `vmctl` with the same state, and close it. The launcher's contents are never touched. A recovery passphrase slot on each VM volume covers a lost TPM or a rebuilt Ubuntu.

## 1. Launcher image
- Ubuntu minimal over Alpine or Buildroot: you asked for compatibility, and it has current amdgpu firmware and vfio tooling, and the same packages as the Ubuntu desktop. Alpine saves a few hundred MB, not worth the friction.
- Contents: kernel, systemd, qemu-system-x86, OVMF, swtpm, cage or plain KMS/SDL fullscreen output, one `vmctl` script. Target size about 1 GB.
- Build script on the bench: `mmdebstrap noble ... | mksquashfs`, then `ukify` wraps kernel + initrd + cmdline into one signed UKI. Pin the package versions with a snapshot and keep the .debs on the stick so the build is reproducible offline.
- Same image on both entries. Only the kernel command line differs: `vm=windows` or `vm=macos`.
- Updates: two launcher partitions (A/B) so a bad image never leaves you unbootable.

## 2. Security of a no-login launcher
What is exposed: the firmware boot menu, the launcher kernel, QEMU, and the guest's own login screen. The guest login (Windows password, macOS login) is effectively your login.
- Read-only root (squashfs plus tmpfs overlay), nothing persists in the launcher.
- Consoles: mask getty and serial-getty, `systemd.unit=` straight to the VM service, disable SysRq and VT switching (`sysrq_always_enabled=0`, kernel `vt.handoff`, no `Ctrl-Alt-Fn`), `quiet`, no emergency shell (`systemd.default_timeout`, mask emergency.service, `rd.shell=0`).
- Network: off by default. If a guest needs internet, give QEMU user-mode NAT only, no host network access, no listening services, no SSH in the launcher.
- QEMU runs as an unprivileged user with only its own volume visible (udev rule plus device cgroup). A guest escape is the real risk, so keep QEMU current and use no USB passthrough you do not need.
- Secure Boot with your own key: sign the UKIs, enroll via the firmware, set a BIOS admin password. Without this, anyone can boot another OS from USB.
- Physical access attacker gets: the launcher image (nothing secret in it), the guest login screen, and ciphertext on the volumes. They do not get the Ubuntu partition (LUKS passphrase) or the VM disks unless the TPM unseals, which requires the untouched signed boot chain (PCR 7 plus 11). An evil-maid swap of the boot chain breaks unsealing.
- Weak spots to accept knowingly: the exchange partition is plain exFAT by design, and a TPM-only unlock means the guest login is the only gate. Add a TPM PIN to the volume if you want a real prompt.
- Ubuntu hidden: the launcher kernel can see the disk, but it cannot read it without the key, and the VM only gets its own volume as a virtio disk.
- macOS note: running macOS on non-Apple hardware is outside Apple's license. It works technically with OSX-KVM; your call.

## 3. Is this better than plain VMs under Ubuntu?
Pros: clean separation, each OS "boots" like its own machine, Radeon 860M passthrough to Windows possible on cold boot (see AMD hardware specifics), Ubuntu stays encrypted and unreachable, the VM definitions are identical everywhere, a rebuild is scripted.
Cons: more moving parts (boot chain, UKI signing, A/B images), VM disks must be fixed-size partitions up front, you cannot use Ubuntu and a launcher VM at the same time (one boots at a time), and graphics are the big one: without GPU passthrough a full-screen Windows VM has only basic virtio/software graphics, so no real 3D. Plain VMs under Ubuntu have the same graphics limit, so this design loses nothing there and gains passthrough only on the cold-boot path.
Verdict: sound, and a good fit for "disaster recovery that rebuilds from a script". Worth doing.

## 4. Desktop access: (a) nested launcher vs (b) direct
(a) Launcher image as a VM on the desktop, which virtualizes Windows.
- Needs nested virtualization (KVM nested works on AMD with `kvm_amd nested=1`, the default, and is mature on Zen, but still adds overhead, mostly disk and interrupt latency, roughly 10 to 30 percent).
- macOS nested is the fragile one.
- No GPU passthrough at all in this path, but you do not have it on the desktop anyway.
- Pro: literally the same image runs everywhere.

(b) Run the same `vmctl run windows` script directly on Ubuntu.
- Same QEMU config, same OVMF vars, same swtpm state, same SMBIOS UUID, so the guest sees identical virtual hardware. This gives the "same image" cleanliness of (a) without the nesting.
- Faster, simpler, and macOS behaves.
- Recommendation: (b) by default, because the sameness comes from the shared definition, not from the launcher image. Keep (a) as an option for testing the launcher image itself.

Locking (both paths):
- The VM volume is opened exclusively: `flock` on the block device from `vmctl` plus a dirty marker on the volume, so a crashed run is detected.
- Across a cold boot there is no overlap because only one OS is on the metal. The real risk is running the same volume twice inside Ubuntu, for example direct and nested together; the flock refuses that.
- No warning is needed in the desktop launcher if the lock handles it; the second start just says "already running".
- Windows Fast Startup is off (it only half shuts down). Hibernation is on since Dec 31 (Beast wants sleep and hibernation to work): Windows hibernates onto its own disk and resumes at its next boot. Resume it the same way it hibernated: hibernated from the boot menu (with the GPU), start it from the boot menu again, not from the Ubuntu desktop. macOS: sleep only by pausing the VM (lid), no hibernation. Details: docs/hardware-handover.md.
- Ubuntu opens only the VM's own LUKS volume, with its keyfile slot; the launcher is never unlocked or mounted.

## AMD hardware specifics: GPU, macOS, virtualization settings
**Radeon 860M passthrough (Windows, cold-boot launcher only)**
- Realistic but not guaranteed. There is one GPU: when the launcher passes it to Windows, the launcher has no display, which is fine because it has nothing to show. On the Ubuntu desktop it is impossible, since Ubuntu needs the GPU.
- Requirements: the iGPU's VBIOS/GOP ROM extracted from the firmware (ACPI VFCT table) and given to QEMU, plus its HDMI/DP audio function passed alongside. The launcher must not load amdgpu (bind the device to vfio-pci at boot).
- Reset bug: AMD iGPUs often cannot reset cleanly after the VM stops. That suits this design: when Windows shuts down, the launcher powers the laptop off instead of restarting the VM.
- Brightness keys, the internal panel's power management and suspend may not work through passthrough. Fallback if it fails: virtio-gpu with basic 2D, usable for office work, no gaming or 3D.
- Built Dec 31 (docs/hardware-handover.md): the launcher binds the GPU at runtime (amdgpu held back at boot), vBIOS from VFCT, optional GOP ROM, a Windows restart becomes a GPU reset + fresh QEMU, automatic fallback to the virtual screen. The built-in screen from a guest is the one thing still unproven.
- No SR-IOV on the 860M, so no sharing the GPU between host and guest.

**macOS on Zen 5**
- macOS has no driver for the Radeon 860M, so there is never GPU acceleration for macOS: no passthrough, software rendering only (VMware SVGA or virtio display). Expect a usable but sluggish UI and no Metal apps, worse at the full 2.8K panel resolution; run macOS scaled at 1440x900 HiDPI or similar.
- OSX-KVM on AMD presents an Intel CPU model (e.g. `-cpu Haswell-noTSX,vendor=GenuineIntel` or Cascadelake-Server plus a few flags). Sequoia boots this way on KVM, but some CPU instructions get trapped, and a later macOS update can break it. Pin the working OpenCore and QEMU CPU settings in the VM definition and test updates before applying them.
- Treat macOS as the least reliable of the three.

**Virtualization settings**
- BIOS: enable AMD-V (SVM) and the IOMMU, set a BIOS admin password, and turn on Secure Boot after enrolling your own key.
- Kernel: AMD IOMMU is on by default; add `iommu=pt` for host performance, and check IOMMU groups for the 860M (`/sys/kernel/iommu_groups`).
- TPM: the P14s AMD uses AMD fTPM (and possibly Microsoft Pluton, selectable in the BIOS). A BIOS update or a "clear TPM" can wipe the sealed keys, so the recovery passphrase slot on every LUKS volume is mandatory. Re-seal after BIOS updates.
- CPU pinning: 8 cores is the budget. Pin whole cores (SMT pairs) and prefer the 4 full Zen 5 cores for the guest. The 4 Zen 5c cores are smaller and clock lower.
- The 860M takes its video memory from system RAM (UMA size set in the BIOS), so set it deliberately, e.g. 4 GB, and subtract it from the budget below.

**Budgets with 64 GB RAM and 8 cores**
| Situation | Windows | macOS | Host (launcher or Ubuntu) |
|---|---|---|---|
| Cold boot, Windows launcher | 48 GB, 7 cores | n/a | about 4 GB, 1 core (+ iGPU UMA) |
| Cold boot, macOS launcher | n/a | 32 GB, 6 cores (more gives macOS little) | about 4 GB, 2 cores |
| Ubuntu desktop, one VM | 24 GB, 4 cores | 16 GB, 4 cores | the rest |
| Ubuntu desktop, both VMs | 16 GB, 3 cores | 12 GB, 3 cores | about 28 GB, 2 cores |
The cores are shared on the desktop rather than strictly pinned; only the cold-boot launcher pins.

**Windows 11 Pro licence**
- The laptop's Windows 11 Pro OEM key is stored in the firmware (ACPI MSDM table), not on the SSD, so wiping or replacing the drive does not lose it.
- Pass that table to the Windows VM (`-acpitable file=MSDM.bin`, read from `/sys/firmware/acpi/tables/MSDM`) and it activates with the laptop's own key. Activation may still need one online check, or a phone or support step, because the virtual hardware ID differs from the original. Same SMBIOS UUID afterwards means it stays activated.
- Licence terms: the OEM licence covers one running instance on this device, and the VM is that instance, since Windows no longer runs on bare metal. Keep it to one Windows VM.
- Save a copy of the MSDM table and the key itself to the stick before the first wipe.
- Keep the stock 1 TB SSD untouched as a spare. It still boots the factory Windows if you ever need the original state or a warranty repair.

## 5. Disk layout (4 TB, about 3.6 TiB usable)
| # | Size | Contents |
|---|---|---|
| 1 | 1 GB | ESP (FAT32), systemd-boot, signed UKIs |
| 2 | 1 GB | /boot for Ubuntu (ext4) |
| 3, 4 | 2 x 4 GB | Launcher A and B (squashfs) |
| 5 | 1.2 TB | Ubuntu, LUKS2 (passphrase) with ext4 or btrfs |
| 6 | 1 TB | Windows: LUKS2 > LVM (disk + state) |
| 7 | 512 GB | macOS: LUKS2 > LVM (disk + state) |
| 8 | rest (about 800 GB) | Exchange, exFAT, shared |
Sizes are adjustable; keep the VM volumes fixed because they cannot grow once the exchange partition follows them (put exchange last, or use LVM if you want resizing). OVMF vars and swtpm state live in each VM volume's `state` LV (see Isolation), never on the launcher or Ubuntu. Back them up: Windows 11 needs its TPM state.

## 6. Internet during a rebuild, and what the stick holds
Needs internet today:
- macOS: OSX-KVM's fetch script downloads the installer from Apple. The stick already has the image, so this becomes offline-capable.
- Windows activation and updates after install. Keep the SMBIOS UUID and TPM state in the VM config so the digital license stays recognised after a rebuild; this is why the definition must be backed up.
- Ubuntu package installs after the base install.
Put on the stick for offline use: Ubuntu installer, a local apt repo or .deb cache for QEMU, OVMF, swtpm, vfio tooling and the launcher build deps, the prebuilt launcher squashfs and the build script, Win11 + virtio ISOs, macOS image, VM definitions (QEMU args, OVMF vars, SMBIOS UUID), the signing key (encrypted), checksums, and a README with the exact order. The stick rebuilds the system, not your data: VM contents need a separate backup.

## What is still unknown, and what can only be tested after Ubuntu is installed
- Whether the Radeon 860M passthrough works on this unit: VBIOS extraction, IOMMU grouping, reset behaviour, internal panel output.
- How Windows activation reacts in the VM with the laptop's MSDM key.
- Nested virtualization performance on this CPU (only matters if (a) is wanted).
- macOS Sequoia stability on Zen 5 with an emulated Intel CPU model, and how sluggish software rendering feels.
- Windows 11 with swtpm: install, BitLocker, activation, and Fast Startup behaviour.
- fTPM sealing (and whether Pluton is on), surviving BIOS updates, and the Secure Boot signing flow with systemd-boot on this firmware.
- Real disk speed and encryption overhead on the internal NVMe.
- Whether the Ubuntu installer cooperates with a pre-made partition table and systemd-boot as the default, or whether GRUB has to stay primary.
