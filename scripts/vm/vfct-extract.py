#!/usr/bin/env python3
"""The AMD iGPU's vBIOS from the firmware's ACPI VFCT table, as a ROM file for QEMU (vfio-pci romfile=).
Usage: vfct-extract.py /sys/firmware/acpi/tables/VFCT OUT.rom [--vendor 1002]
Same layout the Linux amdgpu driver reads (amdgpu_acpi_vfct_bios): an ACPI header, then images, each with
PCI bus/device/function, vendor/device IDs and its length. Writes the first AMD image that is a real PCI ROM (55 AA)."""
import struct, sys

def images(t):
    if len(t) < 76 or t[:4] != b"VFCT":
        raise ValueError("not a VFCT table")
    length = struct.unpack_from("<I", t, 4)[0]
    off = struct.unpack_from("<I", t, 52)[0]          # VBIOSImageOffset, after the 36-byte header + 16-byte UUID
    while off + 28 <= min(length, len(t)):
        bus, dev, fn, vid, did, ssvid, ssid, rev, ilen = struct.unpack_from("<IIIHHHHII", t, off)
        img = t[off + 28: off + 28 + ilen]
        if ilen == 0 or len(img) < ilen:
            break
        yield dict(bus=bus, dev=dev, fn=fn, vid=vid, did=did, ssvid=ssvid, ssid=ssid), img
        off += 28 + ilen

def main(a):
    if len(a) < 2:
        print(__doc__); return 2
    vendor = int(a[a.index("--vendor") + 1], 16) if "--vendor" in a else 0x1002
    t = open(a[0], "rb").read()
    for h, img in images(t):
        if h["vid"] != vendor:
            continue
        if img[:2] != b"\x55\xaa":
            print(f"vBIOS for {h['vid']:04x}:{h['did']:04x} has no ROM signature: skipped", file=sys.stderr); continue
        open(a[1], "wb").write(img)
        print(f"vBIOS {h['vid']:04x}:{h['did']:04x} (subsystem {h['ssvid']:04x}:{h['ssid']:04x}, PCI "
              f"{h['bus']:02x}:{h['dev']:02x}.{h['fn']}) {len(img) // 1024} KiB -> {a[1]}", file=sys.stderr)
        return 0
    print("no AMD vBIOS in the VFCT table", file=sys.stderr); return 1

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
