#!/usr/bin/env python3
"""The AMD GOP driver (what draws the boot screen before Windows' own driver loads) as a PCI option ROM for QEMU.
Usage:
  gop-rom.py --efi AMDGopDriver.efi VENDOR DEVICE OUT.rom        an EFI driver you already have
  gop-rom.py --dump DIR VENDOR DEVICE OUT.rom                     find it in a UEFIExtract dump of Lenovo's BIOS image
VENDOR/DEVICE: the GPU's PCI IDs in hex (lspci -n). The ROM goes on the GPU's audio function (romfile=), as the
Radeon 890M guides do, since the GPU function's own ROM slot holds the vBIOS. Format: UEFI spec, "EFI PCI Expansion
ROM" (what EDK2's EfiRom tool writes), uncompressed."""
import os, struct, sys

def pe_info(pe):
    if pe[:2] != b"MZ":
        raise ValueError("not an EFI (PE) file")
    o = struct.unpack_from("<I", pe, 0x3C)[0]
    if pe[o:o + 4] != b"PE\0\0":
        raise ValueError("no PE header")
    machine = struct.unpack_from("<H", pe, o + 4)[0]
    subsystem = struct.unpack_from("<H", pe, o + 24 + 68)[0]   # same offset in PE32 and PE32+
    return machine, subsystem

def build(pe, vendor, device):
    machine, subsystem = pe_info(pe)
    img_off = 0x40                                             # header 0x1C, PCIR 0x1C..0x38, image aligned
    total = (img_off + len(pe) + 511) // 512 * 512
    rom = bytearray(total)
    struct.pack_into("<HHIHHH", rom, 0, 0xAA55, total // 512, 0x0EF1, subsystem, machine, 0)
    struct.pack_into("<HH", rom, 0x16, img_off, 0x1C)          # EfiImageHeaderOffset, PcirOffset
    rom[0x1C:0x20] = b"PCIR"
    struct.pack_into("<HHHHB3sHHBBHHH", rom, 0x20, vendor, device, 0, 0x1C, 3, bytes([0, 0, 3]),
                     total // 512, 0, 3, 0x80, 0, 0, 0)        # class 03 (display), code type 3 = EFI, last image
    rom[img_off:img_off + len(pe)] = pe
    return bytes(rom)

def find_in_dump(d):
    """UEFIExtract 'all' dump: a folder per file; the GOP driver's folder name or info.txt names it."""
    best = None
    for root, dirs, files in os.walk(d):
        label = root
        if "info.txt" in files:
            label += " " + open(os.path.join(root, "info.txt"), errors="replace").read()
        if "gop" not in label.lower() or "amd" not in label.lower():
            continue
        for r2, _, f2 in os.walk(root):
            if "body.bin" in f2:
                b = open(os.path.join(r2, "body.bin"), "rb").read()
                if b[:2] == b"MZ":
                    try:
                        pe_info(b)
                    except ValueError:
                        continue
                    if best is None or len(b) > len(best[1]):
                        best = (r2, b)
    if not best:
        raise SystemExit("no AMD GOP driver found in the dump")
    print(f"GOP driver: {best[0]}", file=sys.stderr)
    return best[1]

def main(a):
    if len(a) != 5 or a[0] not in ("--efi", "--dump"):
        print(__doc__); return 2
    pe = open(a[1], "rb").read() if a[0] == "--efi" else find_in_dump(a[1])
    rom = build(pe, int(a[2], 16), int(a[3], 16))
    open(a[4], "wb").write(rom)
    print(f"GOP option ROM {len(rom) // 1024} KiB -> {a[4]}", file=sys.stderr)
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
