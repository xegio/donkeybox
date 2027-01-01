#!/usr/bin/env python3
"""Drives the nested rig from outside (run.sh): plugs a USB disk into the outer VM, types on its keyboard, wakes it
from sleep, and checks what the inner VM reports. Prints PASS/FAIL per hand-over feature."""
import json, os, socket, sys, time
sock, out = sys.argv[1], sys.argv[2]
FAILS = []
def log(m): print(time.strftime("%T ") + m, flush=True)
def check(name, ok):
    log(("PASS " if ok else "FAIL ") + name)
    if not ok: FAILS.append(name)
def text(f):
    try: return open(os.path.join(out, f), errors="replace").read()
    except OSError: return ""
def waitfor(f, s, t):
    end = time.time() + t
    while time.time() < end:
        if s in text(f): return True
        time.sleep(3)
    return False
for _ in range(100):
    try: q = socket.socket(socket.AF_UNIX); q.connect(sock); break
    except OSError: time.sleep(0.2)
qf = q.makefile("rw"); qf.readline()
events = []
def cmd(name, **a):
    qf.write(json.dumps({"execute": name, "arguments": a} if a else {"execute": name}) + "\n"); qf.flush()
    while True:
        m = json.loads(qf.readline())
        if "event" in m: events.append(m); continue
        return m
cmd("qmp_capabilities")
def touch(n): open(os.path.join(out, n), "w").close()

t0 = time.time()
check("outer VM boots with an emulated IOMMU", waitfor("outer.log", "IOMMU groups", 900))
def slept(t=300):
    end = time.time() + t
    while time.time() < end:
        cmd("query-status")
        if any(e["event"] == "SUSPEND" for e in events): return True
        time.sleep(2)
    return False
def wake_and_check(marker, t=600):
    time.sleep(5); log(f"waking the 'laptop': {cmd('system_wakeup')}")
    end = time.time() + 60
    while time.time() < end and cmd("query-status").get("return", {}).get("status") != "running": time.sleep(2)
    log(f"outer status: {cmd('query-status')}")
    return waitfor("outer.log", marker, t)

check("launcher code binds the stand-in GPU to vfio-pci", waitfor("outer.log", "BOUND", 300) and "to vfio-pci" in text("outer.log"))
check("inner VM sees the handed-over PCI device (VFIO works)", waitfor("inner.log", "INNER PCI 0x8086:0x10d3", 2400))
log(f"inner VM up after {int(time.time() - t0)} s")
check("inner guest agent runs (lid -> sleep path)", waitfor("inner.log", "QGA running", 300))
check("black-screen check: the first VM drives a screen, nothing shut down", waitfor("outer.log", "Windows drives 1 screen", 600))
r = cmd("device_add", driver="usb-storage", drive="usbdisk", id="tmdisk", bus="oxhci.0", removable=True)
log(f"USB disk plugged into the 'laptop': {r}")
check("USB disk plugged in later reaches the inner VM (hot-plug)", waitfor("inner.log", "INNER USB 46f4:0001", 1500))
for k in ["d", "o", "n", "k", "e", "y"]:
    cmd("send-key", keys=[{"type": "qcode", "data": k}]); time.sleep(0.3)
check("built-in keyboard reaches the inner VM (input-linux grab)", waitfor("inner.log", "EVENT from AT Translated Set 2 keyboard", 600))
touch("go-input")
check("touchpad movement reaches the inner VM as its USB mouse", waitfor("inner.log", "EVENT from QEMU QEMU USB Mouse", 600))
touch("go-keys")
check("volume key on the laptop's extra-buttons device goes to the guest as a key", waitfor("outer.log", "key volumeup -> guest", 300))
check("brightness key: with the GPU handed over the guest owns the panel (goes to its agent, not the host backlight)",
      waitfor("outer.log", "volume-up + brightness-up", 60) and "brightness 1" not in text("outer.log"))
touch("go-touch")
check("touch screen tap reaches the inner VM (its USB tablet)", waitfor("inner.log", "EVENT from QEMU QEMU USB Tablet", 600))
touch("go-lid")
check("lid closed: sent to the 'laptop'", waitfor("outer.log", "lid closed", 120))
# Two levels deep the guest agent's sleep takes longer than the helper waits (it then pauses the VM, its fallback).
# The agent path itself is proven at one level by guest-sleep.sh.
s3 = waitfor("outer.log", "Windows is asleep (S3)", 900)
log("guest slept through its agent (S3)" if s3 else "guest agent too slow two levels deep: VM paused instead (fallback)")
check("...the guest was put to sleep (S3 or paused)", s3 or "VM paused" in text("outer.log"))
check("...then the 'laptop' was sent to sleep (rig: recorded, see outer.sh)", waitfor("outer.log", "laptop going to sleep", 300))
check("...and the guest stays asleep while the lid is still closed", waitfor("outer.log", "laptop sleep command ended", 300)
      and "waking the guest" not in text("outer.log"))
touch("go-lidopen")
check("lid opened: the guest is woken", waitfor("outer.log", "lid opened: waking the guest (ok)" if s3 else "lid opened: VM running again (ok)", 300))
if s3: check("...and carries on where it was (resumed from S3)", waitfor("inner.log", "INNER RESUMED", 900))
check("  the handed-over device is still there after sleep", waitfor("inner.log", "TICK", 60))
r = cmd("device_del", id="tmdisk"); log(f"USB disk unplugged: {r}")
n_boot = text("inner.log").count("INNER BOOT")   # the inner console log is appended to, one block per boot
def waitcount(f, s, n, t):
    end = time.time() + t
    while time.time() < end:
        if text(f).count(s) > n: return True
        time.sleep(5)
    return False
touch("go-reboot")
reset = waitfor("run-windows.log", "resetting the GPU", 1800)
check("guest restart with the GPU handed over: GPU reset, fresh VM started", reset)
n_pci, n_qga = (text("inner.log").count(x) for x in ("INNER PCI 0x8086:0x10d3", "QGA running"))
check("...and a fresh VM booted", reset and waitcount("inner.log", "INNER BOOT", n_boot, 2400))
check("...and it has the device again", reset and waitcount("inner.log", "INNER PCI 0x8086:0x10d3", n_pci, 1200))
check("...and its guest agent", waitcount("inner.log", "QGA running", n_qga, 600))
# The fresh VM draws on no screen (the rig's stand-in answer, set by outer.sh at the restart): the black-screen check
# shuts it down (stopped, since the stand-in ignores the ACPI button) and run-windows.sh hands back to the launcher.
check("black screen (Windows drives no screen): the check shuts it down", waitfor("outer.log", "black screen: Windows has drawn on no screen", 1200))
check("...stops it when it doesn't go", waitfor("outer.log", "stopping the VM", 300))
check("...and run-windows.sh exits 75 (the launcher's virtual-screen fallback)", waitfor("outer.log", "run-windows.sh ended: rc 75", 300)
      and "resetting the GPU and starting Windows again (restart 2)" not in text("run-windows.log"))
check("a GPU QEMU can't take fails fast (the launcher's fallback trigger)", waitfor("outer.log", "FALLBACK check", 900)
      and "rc 0 " not in text("outer.log").split("FALLBACK check")[1][:40])
check("GPU given back to the host driver afterwards", waitfor("outer.log", "released: driver now e1000e", 300))
log("handover.log said:\n" + text("outer.log").split("handover.log:")[-1][:3000] if "handover.log:" in text("outer.log") else "")
log(f"{len(FAILS)} failed: {FAILS}" if FAILS else f"ALL PASSED in {int(time.time() - t0)} s")
sys.exit(1 if FAILS else 0)
