#!/usr/bin/env python3
"""Hardware hand-over helper (scripts/vm/handover.py), vBIOS extraction and the GOP option ROM, without hardware:
a fake QMP server stands in for QEMU, a fake sysfs for the USB bus and battery, FIFOs for the touchpad and lid.
With real QEMU installed (qemu-system-x86_64), the same commands also go to a real QEMU to prove it accepts them.
Run: python3 -I tests/test_handover.py"""
import base64, json, os, shutil, socket, struct, subprocess, sys, tempfile, threading, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VM = os.path.join(ROOT, "scripts", "vm")
FAILS = []

def check(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + (f"  ({detail})" if detail and not cond else ""))
    if not cond: FAILS.append(name)

class FakeQMP:
    """Answers every command with {"return": {}} (or an error for device_add of bus 9), records them, can emit events."""
    def __init__(self, path):
        self.path, self.cmds, self.conn = path, [], None
        self.s = socket.socket(socket.AF_UNIX); self.s.bind(path); self.s.listen(1)
        threading.Thread(target=self.serve, daemon=True).start()
    def serve(self):
        c, _ = self.s.accept(); self.conn = c; f = c.makefile("rw")
        f.write('{"QMP": {"version": {}}}\n'); f.flush()
        for line in f:
            m = json.loads(line); self.cmds.append(m)
            a = m.get("arguments", {})
            if m["execute"] == "device_add" and a.get("hostbus") == 9:
                r = {"error": {"class": "GenericError", "desc": "no such bus"}}
            else:
                r = {"return": {}}
            f.write(json.dumps(r) + "\n"); f.flush()
            if m["execute"] == "stop": self.event("STOP")
        self.f = f
    def event(self, name, data=None):
        self.conn.sendall((json.dumps({"event": name, "data": data or {}, "timestamp": {}}) + "\n").encode())
    def named(self, n): return [c for c in self.cmds if c["execute"] == n]
    def close(self):
        try: self.conn.shutdown(socket.SHUT_RDWR)
        except OSError: pass
        self.conn.close(); self.s.close()

def usbdev(sysd, name, vid, pid, removable, ifc, bus, addr, product="Disk", cls="00", block=None):
    d = os.path.join(sysd, "bus/usb/devices", name); os.makedirs(d + f"/{name}:1.0", exist_ok=True)
    for k, v in dict(idVendor=vid, idProduct=pid, removable=removable, bDeviceClass=cls, busnum=bus, devnum=addr,
                     product=product).items():
        open(os.path.join(d, k), "w").write(v + "\n")
    open(os.path.join(d, f"{name}:1.0/bInterfaceClass"), "w").write(ifc + "\n")
    if block:
        os.makedirs(os.path.join(d, f"{name}:1.0/host0/target0:0:0/0:0:0:0/block/{block}"), exist_ok=True)

def wait(cond, t=8):
    end = time.time() + t
    while time.time() < end:
        if cond(): return True
        time.sleep(0.1)
    return False

def ev(t, c, v): return struct.pack("llHHi", 0, 0, t, c, v)

def test_vfct_and_gop(tmp):
    # A VFCT table as the firmware writes it: header, UUID, offsets, then one image header + a 64 KiB ROM.
    rom = b"\x55\xaa" + bytes(65534)
    hdr = struct.pack("<IIIHHHHII", 0xc4, 0, 0, 0x1002, 0x150e, 0x17aa, 0x2345, 0, len(rom))
    body = bytes(16) + struct.pack("<II", 76, 0) + bytes(16)
    table = bytearray(b"VFCT" + struct.pack("<I", 36 + len(body) + len(hdr) + len(rom)) + bytes(28) + body + hdr + rom)
    open(f"{tmp}/VFCT", "wb").write(table)
    r = subprocess.run([sys.executable, "-I", f"{VM}/vfct-extract.py", f"{tmp}/VFCT", f"{tmp}/vbios.rom"], capture_output=True, text=True)
    out = open(f"{tmp}/vbios.rom", "rb").read() if os.path.exists(f"{tmp}/vbios.rom") else b""
    check("vBIOS taken out of the VFCT table", r.returncode == 0 and out == rom, r.stderr)
    open(f"{tmp}/bad", "wb").write(b"XXXX" + bytes(100))
    r = subprocess.run([sys.executable, "-I", f"{VM}/vfct-extract.py", f"{tmp}/bad", f"{tmp}/x.rom"], capture_output=True)
    check("a table that isn't VFCT is refused", r.returncode != 0)
    # GOP: a tiny PE32+ EFI boot-service driver (subsystem 11, machine x64) wrapped as a PCI option ROM.
    pe = bytearray(512); pe[:2] = b"MZ"; struct.pack_into("<I", pe, 0x3c, 0x80); pe[0x80:0x84] = b"PE\0\0"
    struct.pack_into("<H", pe, 0x84, 0x8664); struct.pack_into("<H", pe, 0x98, 0x20b); struct.pack_into("<H", pe, 0x98 + 68, 11)
    os.makedirs(f"{tmp}/dump/12 AMDGopDriver/0 PE32 image section"); open(f"{tmp}/dump/12 AMDGopDriver/0 PE32 image section/body.bin", "wb").write(pe)
    r = subprocess.run([sys.executable, "-I", f"{VM}/gop-rom.py", "--dump", f"{tmp}/dump", "1002", "150e", f"{tmp}/gop.rom"], capture_output=True, text=True)
    g = open(f"{tmp}/gop.rom", "rb").read() if os.path.exists(f"{tmp}/gop.rom") else b""
    ok = (len(g) % 512 == 0 and g[:2] == b"\x55\xaa" and struct.unpack_from("<I", g, 4)[0] == 0x0EF1
          and struct.unpack_from("<HH", g, 8) == (11, 0x8664) and g[0x1c:0x20] == b"PCIR"
          and struct.unpack_from("<HH", g, 0x20) == (0x1002, 0x150e) and g[0x30] == 3 and g[0x31] == 0x80
          and g[0x40:0x40 + 512] == bytes(pe))
    check("GOP driver found in a UEFIExtract dump and wrapped as an EFI option ROM", r.returncode == 0 and ok, r.stderr)

def test_helper(tmp):
    sysd = f"{tmp}/sys"; os.makedirs(f"{sysd}/class/power_supply/BAT0")
    for k, v in dict(type="Battery", capacity="80", status="Discharging").items():
        open(f"{sysd}/class/power_supply/BAT0/{k}", "w").write(v)
    open(f"{sysd}/mounts", "w").write("/dev/sdz1 /media/x vfat rw 0 0\n")
    usbdev(sysd, "1-1", "27c6", "6594", "fixed", "ff", "1", "2", "Fingerprint")      # the laptop's own: stays out
    usbdev(sysd, "3-1", "0bda", "9210", "removable", "08", "3", "4", "Old stick")     # plugged in before the VM
    qmp = FakeQMP(f"{tmp}/qmp.sock"); state = f"{tmp}/state"; os.makedirs(state)
    tp, lid = f"{tmp}/touchpad", f"{tmp}/lid"; os.mkfifo(tp); os.mkfifo(lid)
    env = dict(os.environ, DBX_SYS=sysd, DBX_POLL="0.2", DBX_SUSPEND_CMD=f"echo slept >>{tmp}/suspended")
    p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmp.sock", "--state", state,
                          "--guest", "macos", "--usb", "all", "--touchpad", tp, "--lid", lid, "--host-suspend", "yes",
                          "--battery-hibernate", "5", "--internal", "27c6:6594"], env=env, stderr=open(f"{tmp}/h.log", "w"))
    tpw = os.open(tp, os.O_WRONLY); lidw = os.open(lid, os.O_WRONLY)
    try:
        check("helper connects to QMP", wait(lambda: qmp.named("qmp_capabilities")))
        check("a USB drive already plugged in at start goes to the guest (launcher mode)",
              wait(lambda: any(c["arguments"].get("hostbus") == 3 for c in qmp.named("device_add"))))
        check("the fingerprint reader (given at start by vendor:product) is not added twice",
              not any(c["arguments"].get("hostbus") == 1 for c in qmp.named("device_add")))
        usbdev(sysd, "2-3", "05ac", "1234", "removable", "08", "2", "7", "Time Machine")
        check("a Time Machine drive plugged in later goes to the guest",
              wait(lambda: any(c["arguments"].get("hostbus") == 2 and c["arguments"].get("hostaddr") == 7
                              and c["arguments"].get("driver") == "usb-host" and c["arguments"].get("bus") == "dbxxhci.0"
                              for c in qmp.named("device_add"))))
        usbdev(sysd, "2-4", "0781", "5583", "removable", "08", "2", "8", "Mounted stick", block="sdz")
        time.sleep(0.8)
        check("a drive Ubuntu has mounted is never handed over",
              not any(c["arguments"].get("hostaddr") == 8 for c in qmp.named("device_add")))
        usbdev(sysd, "9-1", "1111", "2222", "removable", "08", "9", "1", "Refused")
        wait(lambda: any(c["arguments"].get("hostbus") == 9 for c in qmp.named("device_add")))
        time.sleep(0.6)
        check("a device QEMU refuses is tried once, not in a loop",
              sum(c["arguments"].get("hostbus") == 9 for c in qmp.named("device_add")) == 1)
        shutil.rmtree(f"{sysd}/bus/usb/devices/2-3")
        check("unplugging takes it out of the guest",
              wait(lambda: any(c["arguments"].get("id") == "dbxusb-2_3" for c in qmp.named("device_del"))))
        # Touchpad: one finger moves right, then a quick tap, then two fingers move up (scroll).
        os.write(tpw, ev(1, 0x14a, 1) + ev(1, 0x145, 1) + ev(3, 0, 1000) + ev(3, 1, 500) + ev(0, 0, 0)
                 + ev(3, 0, 1240) + ev(0, 0, 0) + ev(1, 0x14a, 0) + ev(1, 0x145, 0) + ev(0, 0, 0))
        moved = lambda: [e for c in qmp.named("input-send-event") for e in c["arguments"]["events"] if e["type"] == "rel"]
        check("finger movement becomes mouse movement (to the guest's USB mouse)",
              wait(lambda: any(e["data"]["axis"] == "x" and e["data"]["value"] > 0 for e in moved()))
              and qmp.named("human-monitor-command"))
        os.write(tpw, ev(1, 0x14a, 1) + ev(1, 0x145, 1) + ev(0, 0, 0) + ev(1, 0x14a, 0) + ev(1, 0x145, 0) + ev(0, 0, 0))
        btn = lambda b: [e for c in qmp.named("input-send-event") for e in c["arguments"]["events"]
                         if e["type"] == "btn" and e["data"]["button"] == b]
        check("a quick tap is a left click", wait(lambda: len(btn("left")) >= 2))
        os.write(tpw, ev(1, 0x14a, 1) + ev(1, 0x14d, 1) + ev(3, 1, 900) + ev(0, 0, 0) + ev(3, 1, 500) + ev(0, 0, 0)
                 + ev(1, 0x14d, 0) + ev(1, 0x14a, 0) + ev(0, 0, 0))
        check("two fingers up scroll (wheel), they don't move the pointer", wait(lambda: len(btn("wheel-down")) >= 2))
        os.write(tpw, ev(1, 0x14a, 1) + ev(1, 0x14d, 1) + ev(0, 0, 0) + ev(1, 0x14d, 0) + ev(1, 0x14a, 0) + ev(0, 0, 0))
        check("a two-finger tap is a right click", wait(lambda: len(btn("right")) >= 2))
        # Lid: closed -> macOS has no guest agent, so the VM pauses, then the laptop sleeps; open -> VM runs on.
        os.write(lidw, ev(5, 0, 1) + ev(0, 0, 0))
        check("lid closed: VM paused", wait(lambda: qmp.named("stop")))
        check("lid closed: then the laptop sleeps", wait(lambda: os.path.exists(f"{tmp}/suspended")))
        os.write(lidw, ev(5, 0, 0) + ev(0, 0, 0))
        check("lid opened: VM runs again", wait(lambda: qmp.named("cont")))
        # Battery: 4% and discharging -> clean shutdown (macOS); only once.
        open(f"{sysd}/class/power_supply/BAT0/capacity", "w").write("4")
        check("battery nearly empty: guest shut down cleanly", wait(lambda: qmp.named("system_powerdown"), 15))
        time.sleep(0.5)
        check("...and only once", len(qmp.named("system_powerdown")) == 1)
        # Guest goes to sleep on its own (SUSPEND event): the laptop follows, then the guest is woken.
        os.remove(f"{tmp}/suspended")
        qmp.event("SUSPEND")
        check("guest asleep by itself: the laptop sleeps too", wait(lambda: os.path.exists(f"{tmp}/suspended")))
        check("...and the guest is woken when the laptop is", wait(lambda: qmp.named("system_wakeup")))
        qmp.event("SHUTDOWN", {"guest": True, "reason": "guest-reset"})
        check("the shutdown reason is written for run-windows.sh's GPU reset",
              wait(lambda: open(f"{state}/last-shutdown").read().strip() == "guest-reset" if os.path.exists(f"{state}/last-shutdown") else False))
        qmp.close()
        check("helper stops when QEMU goes away", wait(lambda: p.poll() is not None, 10))
    finally:
        if p.poll() is None: p.kill()
        os.close(tpw); os.close(lidw)
    print(open(f"{tmp}/h.log").read())

def test_desktop_mode(tmp):
    sysd = f"{tmp}/sys2"; os.makedirs(sysd)
    open(f"{sysd}/mounts", "w").write("")
    usbdev(sysd, "3-1", "0bda", "9210", "removable", "08", "3", "4", "Ubuntu's stick")   # there before: Ubuntu's
    usbdev(sysd, "3-2", "046d", "c52b", "removable", "03", "3", "5", "Mouse receiver")
    qmp = FakeQMP(f"{tmp}/qmp2.sock"); state = f"{tmp}/state2"; os.makedirs(state)
    p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmp2.sock", "--state", state,
                          "--guest", "windows", "--usb", "drives", "--host-suspend", "no"],
                         env=dict(os.environ, DBX_SYS=sysd, DBX_POLL="0.2"), stderr=subprocess.DEVNULL)
    try:
        wait(lambda: qmp.named("qmp_capabilities")); time.sleep(0.6)
        usbdev(sysd, "3-3", "1058", "2620", "removable", "08", "3", "6", "New drive")
        usbdev(sysd, "3-4", "1532", "0084", "removable", "03", "3", "7", "New mouse")
        check("desktop: a drive plugged in while Windows runs goes to Windows",
              wait(lambda: any(c["arguments"].get("hostaddr") == 6 for c in qmp.named("device_add"))))
        time.sleep(0.6)
        added = {c["arguments"].get("hostaddr") for c in qmp.named("device_add")}
        check("desktop: drives that were already there and other devices stay with Ubuntu", added == {6}, added)
    finally:
        qmp.close(); p.kill()

class FakeQGA:
    """A Windows guest agent: answers guest-sync/guest-ping, records suspend requests and (like Windows) goes to sleep:
    the fake QMP then reports SUSPEND."""
    def __init__(self, path, qmp, screens=1):
        self.cmds, self.qmp, self.screens = [], qmp, screens
        self.s = socket.socket(socket.AF_UNIX); self.s.bind(path); self.s.listen(4)
        threading.Thread(target=self.serve, daemon=True).start()
    def serve(self):
        while True:
            c, _ = self.s.accept(); f = c.makefile("rw")
            for line in f:
                m = json.loads(line); self.cmds.append(m["execute"])
                if m["execute"] == "guest-sync": f.write(json.dumps({"return": m["arguments"]["id"]}) + "\n"); f.flush()
                elif m["execute"] == "guest-ping": f.write('{"return": {}}\n'); f.flush()
                elif m["execute"] == "guest-suspend-ram": threading.Timer(0.5, self.qmp.event, ["SUSPEND"]).start()
                elif m["execute"] == "guest-exec":      # the black-screen check's PowerShell line
                    self.exec_args = m["arguments"]; f.write('{"return": {"pid": 7}}\n'); f.flush()
                elif m["execute"] == "guest-exec-status":
                    out = base64.b64encode(f"DBX-SCREEN {self.screens}\r\n".encode()).decode()
                    f.write(json.dumps({"return": {"exited": True, "exitcode": 0, "out-data": out}}) + "\n"); f.flush()
            c.close()

def test_windows_sleep(tmp):
    sysd = f"{tmp}/sys3"; os.makedirs(f"{sysd}/class/power_supply/BAT0")
    for k, v in dict(type="Battery", capacity="50", status="Discharging").items():
        open(f"{sysd}/class/power_supply/BAT0/{k}", "w").write(v)
    qmp = FakeQMP(f"{tmp}/qmp3.sock"); qga = FakeQGA(f"{tmp}/qga3.sock", qmp); state = f"{tmp}/state3"; os.makedirs(state)
    lid = f"{tmp}/lid3"; os.mkfifo(lid)
    p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmp3.sock", "--state", state,
                          "--guest", "windows", "--qga", f"{tmp}/qga3.sock", "--usb", "none", "--lid", lid, "--host-suspend", "yes"],
                         env=dict(os.environ, DBX_SYS=sysd, DBX_POLL="0.2", DBX_SUSPEND_CMD=f"echo slept >>{tmp}/suspended3"),
                         stderr=open(f"{tmp}/h3.log", "w"))
    lidw = os.open(lid, os.O_WRONLY)
    try:
        wait(lambda: qmp.named("qmp_capabilities"))
        os.write(lidw, ev(5, 0, 1) + ev(0, 0, 0))
        check("Windows, lid closed: asked to sleep through its guest agent (S3), not paused",
              wait(lambda: "guest-suspend-ram" in qga.cmds) and wait(lambda: os.path.exists(f"{tmp}/suspended3")) and not qmp.named("stop"))
        os.write(lidw, ev(5, 0, 0) + ev(0, 0, 0))
        check("Windows, lid opened: woken from S3 (system_wakeup)", wait(lambda: qmp.named("system_wakeup")))
        open(f"{sysd}/class/power_supply/BAT0/capacity", "w").write("3")
        check("Windows, battery 3%: hibernates through its guest agent (not a shutdown)",
              wait(lambda: "guest-suspend-disk" in qga.cmds, 15) and not qmp.named("system_powerdown"))
    finally:
        qmp.close(); p.kill(); os.close(lidw)
    print(open(f"{tmp}/h3.log").read())

def test_real_qemu(tmp):
    """The QMP commands handover.py sends, against a real QEMU (no guest OS needed): QEMU must accept them."""
    q = shutil.which("qemu-system-x86_64")
    if not q:
        print("skip real QEMU check (no qemu-system-x86_64)"); return
    sock = f"{tmp}/real.sock"
    p = subprocess.Popen([q, "-machine", "q35", "-accel", "tcg", "-m", "128", "-display", "none", "-nodefaults",
                          "-device", "qemu-xhci,id=dbxxhci", "-device", "usb-mouse,id=dbxmouse", "-device", "usb-tablet,id=dbxtablet", "-device", "usb-kbd",
                          "-global", "ICH9-LPC.disable_s3=0", "-global", "ICH9-LPC.disable_s4=0", "-no-reboot",
                          "-qmp", f"unix:{sock},server=on,wait=off", "-S"], stderr=subprocess.PIPE)
    try:
        for _ in range(50):
            if os.path.exists(sock): break
            time.sleep(0.1)
        sys.path.insert(0, VM); import importlib; h = importlib.import_module("handover")
        events = []; c = h.QMP(sock, events.append); c.connect()
        c.cmd("cont")
        check("real QEMU: the touchpad's mouse becomes the USB mouse (not PS/2, which macOS can't use)",
              h.ensure_mouse(c) and "* Mouse #3: QEMU HID Mouse" in c.cmd("human-monitor-command", **{"command-line": "info mice"})["return"])
        r = c.cmd("input-send-event", events=[{"type": "rel", "data": {"axis": "x", "value": 5}},
                  {"type": "btn", "data": {"down": True, "button": "wheel-down"}}])
        check("real QEMU takes the touchpad's mouse events without a screen (GPU mode)", "return" in r, r)
        r = c.cmd("device_add", driver="usb-host", id="dbxusb_t", bus="dbxxhci.0", hostbus=250, hostaddr=99)
        check("real QEMU parses a USB hot-plug (usb-host on dbxxhci; no such device here)",
              "return" in r or "failed to find host usb device 250:99" in json.dumps(r), r)
        r = c.cmd("device_add", driver="usb-host", bus="dbxxhci.0", vendorid=0x27c6, productid=0x6594, id="fp")
        check("real QEMU takes the fingerprint reader by vendor:product", "return" in r, r)
        check("real QEMU: stop / cont (lid pause)", "return" in c.cmd("stop") and "return" in c.cmd("cont"))
        r = c.cmd("system_wakeup")
        check("real QEMU: system_wakeup exists (S3 wake)", "return" in r or "not" in json.dumps(r).lower(), r)
        r = c.cmd("input-send-event", events=[{"type": "abs", "data": {"axis": "x", "value": 16000}},
                  {"type": "abs", "data": {"axis": "y", "value": 9000}}, {"type": "btn", "data": {"down": True, "button": "left"}}])
        check("real QEMU takes a touch-screen tap (absolute position + click) without a screen", "return" in r, r)
        r = c.cmd("send-key", keys=[{"type": "qcode", "data": k} for k in ("meta_l", "l")])
        check("real QEMU takes the lock keys (Win+L) and the volume keys", "return" in r and
              all("return" in c.cmd("send-key", keys=[{"type": "qcode", "data": k}]) for k in ("volumeup", "volumedown", "audiomute")), r)
        c.cmd("quit")
    finally:
        try: p.wait(10)
        except subprocess.TimeoutExpired: p.kill()

def test_screen_check(tmp):
    """With the Radeon handed over: Windows drawing on no screen is shut down (and stopped if it doesn't go), so the
    launcher falls back; a screen found ends the check; no guest agent at all never shuts anything down."""
    env = dict(os.environ, DBX_SYS=f"{tmp}/nosys", DBX_POLL="0.2", DBX_SCREEN_POLL="0.3", DBX_SCREEN_GRACE="1",
               DBX_SCREEN_BOOT_WAIT="1", DBX_SCREEN_QUIT_WAIT="1", DBX_QGA_TIMEOUT="1")
    def run(n, screens, with_qga=True, seen=False):
        qmp = FakeQMP(f"{tmp}/qmps{n}.sock"); state = f"{tmp}/states{n}"; os.makedirs(state)
        if seen: open(f"{state}/qga-seen", "w").write("before\n")
        qga = FakeQGA(f"{tmp}/qgas{n}.sock", qmp, screens) if with_qga else None
        p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmps{n}.sock", "--state", state,
                              "--guest", "windows", "--qga", f"{tmp}/qgas{n}.sock", "--usb", "none", "--screen-check", "yes"],
                             env=env, stderr=open(f"{tmp}/hs{n}.log", "w"))
        return qmp, qga, state, p
    qmp, qga, state, p = run(1, 0)
    try:
        check("no screen: Windows is asked to shut down, then stopped", wait(lambda: qmp.named("system_powerdown"), 20)
              and wait(lambda: qmp.named("quit"), 10))
        check("  STATE/no-screen written (run-windows.sh exits 75 on it)", os.path.exists(f"{state}/no-screen"))
        check("  Windows was asked through PowerShell for its active monitors", "WmiMonitorBasicDisplayParams" in
              " ".join(getattr(qga, "exec_args", {}).get("arg", [])))
        check("  the guest agent is remembered (qga-seen)", os.path.exists(f"{state}/qga-seen"))
    finally: qmp.close(); p.kill()
    qmp, qga, state, p = run(2, 1)
    try:
        check("a screen: the check ends, nothing is shut down", wait(lambda: "drives 1 screen" in open(f"{tmp}/hs2.log").read(), 20)
              and (time.sleep(2) or True) and not qmp.named("system_powerdown") and not os.path.exists(f"{state}/no-screen"))
    finally: qmp.close(); p.kill()
    qmp, _, state, p = run(3, 0, with_qga=False, seen=True)
    try:
        check("no answer at all (Windows updating before sign-in?): never shut down, only logged",
              wait(lambda: "still waiting" in open(f"{tmp}/hs3.log").read(), 20) and (time.sleep(2) or True)
              and not qmp.named("system_powerdown") and not os.path.exists(f"{state}/no-screen"))
    finally: qmp.close(); p.kill()
    qmp2 = p = None
    try:
        qmp2 = FakeQMP(f"{tmp}/qmps5.sock"); os.makedirs(f"{tmp}/states5")
        FakeQGA(f"{tmp}/qgas5.sock", qmp2, 0)
        p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmps5.sock", "--state", f"{tmp}/states5",
                              "--guest", "windows", "--qga", f"{tmp}/qgas5.sock", "--usb", "none", "--screen-check", "no"],
                             env=env, stderr=open(f"{tmp}/hs5.log", "w"))
        check("without the Radeon (--screen-check no): no screen is no reason to shut down; qga-seen still noted",
              wait(lambda: os.path.exists(f"{tmp}/states5/qga-seen"), 20) and (time.sleep(3) or True) and not qmp2.named("system_powerdown"))
    finally:
        if qmp2: qmp2.close()
        if p: p.kill()

def test_usb_flags(tmp):
    """Port flags don't decide alone: a USB drive on a port the firmware calls "fixed" still goes to the guest."""
    sysd = f"{tmp}/sysu"; os.makedirs(sysd); open(f"{sysd}/mounts", "w").write("")
    qmp = FakeQMP(f"{tmp}/qmpu.sock"); state = f"{tmp}/stateu"; os.makedirs(state)
    p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmpu.sock", "--state", state,
                          "--guest", "windows", "--usb", "all", "--internal", "27c6:6594"],
                         env=dict(os.environ, DBX_SYS=sysd, DBX_POLL="0.2"), stderr=open(f"{tmp}/hu.log", "w"))
    try:
        wait(lambda: qmp.named("qmp_capabilities")); time.sleep(0.5)
        usbdev(sysd, "2-5", "0781", "5583", "fixed", "08", "2", "9", "Stick on a 'fixed' port")
        usbdev(sysd, "1-1", "27c6", "6594", "unknown", "ff", "1", "2", "Fingerprint")
        check("a drive on a port flagged 'fixed' is handed over", wait(lambda: any(c["arguments"].get("hostaddr") == 9 for c in qmp.named("device_add"))))
        time.sleep(1)
        check("  the built-in fingerprint reader (in --internal) is not hot-plugged a second time",
              not any(c["arguments"].get("hostaddr") == 2 for c in qmp.named("device_add")))
    finally: qmp.close(); p.kill()

def test_lid_and_battery(tmp):
    """Gap list item 7: lock before sleep, hibernate at lid close when the laptop may not sleep (Radeon handed over),
    a battery warning before the save, timer wake-ups while asleep, and the hibernation marker (item 10)."""
    def bat(d, cap, st="Discharging"):
        os.makedirs(f"{d}/class/power_supply/BAT0", exist_ok=True)
        for k, v in dict(type="Battery", capacity=str(cap), status=st).items():
            open(f"{d}/class/power_supply/BAT0/{k}", "w").write(v)
    def start(tag, args, env=None):
        sysd = f"{tmp}/sys{tag}"; bat(sysd, 60)
        qmp = FakeQMP(f"{tmp}/qmp{tag}.sock"); qga = FakeQGA(f"{tmp}/qga{tag}.sock", qmp)
        state = f"{tmp}/state{tag}"; os.makedirs(state); lid = f"{tmp}/lid{tag}"; os.mkfifo(lid)
        e = dict(os.environ, DBX_SYS=sysd, DBX_POLL="0.1", DBX_LOCK_WAIT="0.1", DBX_WAKE_SETTLE="0.2",
                 DBX_SUSPEND_CMD=f"echo slept >>{tmp}/susp{tag}"); e.update(env or {})
        p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmp{tag}.sock", "--state", state,
                              "--guest", "windows", "--qga", f"{tmp}/qga{tag}.sock", "--usb", "none", "--lid", lid] + args,
                             env=e, stderr=open(f"{tmp}/h{tag}.log", "w"))
        lidw = os.open(lid, os.O_WRONLY); wait(lambda: qmp.named("qmp_capabilities"))
        return qmp, qga, state, sysd, lidw, p
    keys = lambda qmp: [[k["data"] for k in c["arguments"]["keys"]] for c in qmp.named("send-key")]

    # 1. The Radeon handed over, laptop sleep off: lid closed -> locked, then Windows hibernates (no S3, no pause).
    qmp, qga, state, sysd, lidw, p = start("L1", ["--host-suspend", "no", "--lid-off", "hibernate", "--mode", "gpu"])
    try:
        os.write(lidw, ev(5, 0, 1) + ev(0, 0, 0))
        check("Radeon mode, lid closed: Windows locked first (Win+L)", wait(lambda: ["meta_l", "l"] in keys(qmp)))
        check("Radeon mode, lid closed: Windows hibernates (the laptop then powers off)",
              wait(lambda: "guest-suspend-disk" in qga.cmds) and "guest-suspend-ram" not in qga.cmds and not qmp.named("stop"))
        check("  the hibernation is noted with its mode (STATE/hibernated = gpu)",
              wait(lambda: os.path.exists(f"{state}/hibernated")) and open(f"{state}/hibernated").read().strip() == "gpu")
        check("  the laptop is not put to sleep", not os.path.exists(f"{tmp}/suspL1"))
    finally:
        qmp.close(); p.kill(); os.close(lidw)

    # 2. Laptop sleep allowed: lock, S3, laptop sleeps; timer wake-ups while the lid stays shut; battery drains while
    #    asleep -> Windows is woken and hibernated.
    qmp, qga, state, sysd, lidw, p = start("L2", ["--host-suspend", "yes", "--mode", "virtual", "--battery-warn", "15"],
                                          env=dict(DBX_SUSPEND_LOOP="1", DBX_SUSPEND_CMD=f"sleep 0.3; echo slept >>{tmp}/suspL2"))
    try:
        os.write(lidw, ev(5, 0, 1) + ev(0, 0, 0))
        check("lid closed: Windows locked before it sleeps", wait(lambda: "guest-suspend-ram" in qga.cmds) and ["meta_l", "l"] in keys(qmp))
        n = lambda: len(open(f"{tmp}/suspL2").read().split()) if os.path.exists(f"{tmp}/suspL2") else 0
        check("lid still closed after a timer wake-up: the laptop goes back to sleep", wait(lambda: n() >= 2))
        check("  the guest stays asleep meanwhile", not qmp.named("system_wakeup"))
        bat(sysd, 4)
        check("battery low while asleep: the guest is woken and hibernated",
              wait(lambda: qmp.named("system_wakeup")) and wait(lambda: "guest-suspend-disk" in qga.cmds, 20))
        k = n(); time.sleep(1.5)
        check("  and the laptop stops going back to sleep", n() == k)
    finally:
        qmp.close(); p.kill(); os.close(lidw)

    # 3. Awake, battery falls to the warning level: one message inside Windows, then the save at 5%.
    qmp, qga, state, sysd, lidw, p = start("L3", ["--host-suspend", "yes", "--battery-warn", "15"])
    try:
        bat(sysd, 14)
        check("battery 14%: a warning inside Windows (msg.exe through the guest agent)",
              wait(lambda: getattr(qga, "exec_args", {}).get("path") == "msg.exe", 15))
        time.sleep(4)
        check("  shown once", qga.cmds.count("guest-exec") == 1, qga.cmds.count("guest-exec"))
        check("  nothing saved yet", "guest-suspend-disk" not in qga.cmds)
    finally:
        qmp.close(); p.kill(); os.close(lidw)

    # 4. The marker goes once Windows answers again after a start (resumed or restarted).
    tag = "L4"; sysd = f"{tmp}/sys{tag}"; bat(sysd, 60, "Charging")
    qmp = FakeQMP(f"{tmp}/qmp{tag}.sock"); qga = FakeQGA(f"{tmp}/qga{tag}.sock", qmp)
    state = f"{tmp}/state{tag}"; os.makedirs(state); open(f"{state}/hibernated", "w").write("gpu\n")
    p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmp{tag}.sock", "--state", state,
                          "--guest", "windows", "--qga", f"{tmp}/qga{tag}.sock", "--usb", "none"],
                         env=dict(os.environ, DBX_SYS=sysd, DBX_POLL="0.1", DBX_SCREEN_POLL="0.2"), stderr=open(f"{tmp}/h{tag}.log", "w"))
    try:
        check("Windows answers after the start: hibernation marker cleared", wait(lambda: not os.path.exists(f"{state}/hibernated")))
        check("  the log says the guest agent answered", wait(lambda: "guest agent answered" in open(f"{tmp}/h{tag}.log").read()))
    finally:
        qmp.close(); p.kill()
    for t in ("L1", "L2", "L3"): print(open(f"{tmp}/h{t}.log").read())

def test_install_usb(tmp):
    """Gap list item 9: during the macOS install, USB drives go to macOS, also one plugged in first; never the stick
    the installer is read from, never one Ubuntu mounted (until ejected), never one held by dm-crypt/LVM."""
    sysd = f"{tmp}/sysi"; os.makedirs(sysd); open(f"{sysd}/mounts", "w").write("/dev/sdc1 /media/beast/TM hfsplus ro 0 0\n")
    usbdev(sysd, "2-1", "0781", "5583", "removable", "08", "2", "3", "DonkeyBox stick", block="sdb")
    usbdev(sysd, "2-2", "1058", "2620", "removable", "08", "2", "4", "Time Machine", block="sdc")
    usbdev(sysd, "2-3", "04e8", "4001", "removable", "08", "2", "5", "Rehearsal drive", block="sdd")
    usbdev(sysd, "2-4", "046d", "c52b", "removable", "03", "2", "6", "Mouse receiver")
    os.makedirs(f"{sysd}/class/block/sdd2/holders/dm-0")           # an open LUKS volume on its partition 2
    os.makedirs(os.path.join(sysd, "bus/usb/devices/2-3/2-3:1.0/host0/target0:0:0/0:0:0:0/block/sdd/sdd2"))
    qmp = FakeQMP(f"{tmp}/qmpi.sock"); state = f"{tmp}/statei"; os.makedirs(state)
    p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmpi.sock", "--state", state,
                          "--guest", "macos", "--usb", "install", "--host-suspend", "no", "--battery-hibernate", "0",
                          "--skip-disk", "sdb"], env=dict(os.environ, DBX_SYS=sysd, DBX_POLL="0.2"), stderr=open(f"{tmp}/hi.log", "w"))
    addrs = lambda: {c["arguments"].get("hostaddr") for c in qmp.named("device_add")}
    try:
        wait(lambda: qmp.named("qmp_capabilities")); time.sleep(1)
        check("install: the stick the installer is read from is never handed over", 3 not in addrs(), addrs())
        check("install: a drive Ubuntu mounted stays, with a line saying to eject it",
              4 not in addrs() and wait(lambda: "eject it in Files" in open(f"{tmp}/hi.log").read()))
        check("install: a drive held by dm-crypt/LVM (the rehearsal drive) stays", 5 not in addrs(), addrs())
        check("install: no mice, keyboards etc. (drives only)", 6 not in addrs(), addrs())
        open(f"{sysd}/mounts", "w").write("")
        check("install: once ejected, the Time Machine drive goes to macOS (plugged in before the VM started)",
              wait(lambda: 4 in addrs()))
        usbdev(sysd, "2-5", "0bc2", "ab38", "removable", "08", "2", "7", "Late drive", block="sde")
        check("install: a drive plugged in later goes too", wait(lambda: 7 in addrs()))
    finally:
        qmp.close(); p.kill()

def test_hotkeys(tmp):
    """Gap list item 8: brightness and volume keys outside the grabbed keyboard (Video Bus, ThinkPad extra buttons)."""
    def run(tag, panel, guest):
        sysd = f"{tmp}/sysk{tag}"; b = f"{sysd}/class/backlight/amdgpu_bl1"; os.makedirs(b)
        open(f"{b}/max_brightness", "w").write("255"); open(f"{b}/brightness", "w").write("128")
        qmp = FakeQMP(f"{tmp}/qmpk{tag}.sock"); qga = FakeQGA(f"{tmp}/qgak{tag}.sock", qmp)
        state = f"{tmp}/statek{tag}"; os.makedirs(state); hk = f"{tmp}/hk{tag}"; os.mkfifo(hk)
        args = ["--guest", guest, "--usb", "none", "--hotkeys", hk, "--panel", panel]
        if guest == "windows": args += ["--qga", f"{tmp}/qgak{tag}.sock"]
        p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmpk{tag}.sock", "--state", state] + args,
                             env=dict(os.environ, DBX_SYS=sysd, DBX_POLL="0.1"), stderr=open(f"{tmp}/hk{tag}.log", "w"))
        w = os.open(hk, os.O_WRONLY); wait(lambda: qmp.named("qmp_capabilities"))
        return qmp, qga, b, w, p
    qmp, qga, b, w, p = run("1", "host", "macos")
    try:
        os.write(w, ev(1, 115, 1) + ev(0, 0, 0) + ev(1, 115, 0) + ev(0, 0, 0))
        check("volume up from the extra buttons goes to the guest as volumeup",
              wait(lambda: any(k["data"] == "volumeup" for c in qmp.named("send-key") for k in c["arguments"]["keys"])))
        os.write(w, ev(1, 225, 1) + ev(0, 0, 0) + ev(1, 225, 0) + ev(0, 0, 0))
        check("virtual screen: brightness up sets the laptop's backlight (+10%)", wait(lambda: open(f"{b}/brightness").read().strip() == "153"))
        for _ in range(20): os.write(w, ev(1, 224, 1) + ev(0, 0, 0) + ev(1, 224, 0) + ev(0, 0, 0))
        time.sleep(1)
        check("  brightness down never goes fully dark", int(open(f"{b}/brightness").read()) == 12, open(f"{b}/brightness").read())
    finally:
        qmp.close(); p.kill(); os.close(w)
    qmp, qga, b, w, p = run("2", "guest", "windows")
    try:
        os.write(w, ev(1, 225, 1) + ev(0, 0, 0) + ev(1, 225, 0) + ev(0, 0, 0))
        check("Radeon handed over: brightness up asks Windows (WmiSetBrightness through its agent)",
              wait(lambda: "WmiSetBrightness" in " ".join(getattr(qga, "exec_args", {}).get("arg", [])) and "+ (10)" in " ".join(qga.exec_args["arg"])))
        check("  and leaves the launcher's backlight alone", open(f"{b}/brightness").read().strip() == "128")
    finally:
        qmp.close(); p.kill(); os.close(w)

def test_touchscreen(tmp):
    """Gap list item 8: the touch screen as the guest's tablet pointer: position scaled to 0-32767, touch = left button."""
    qmp = FakeQMP(f"{tmp}/qmpts.sock"); state = f"{tmp}/statets"; os.makedirs(state); ts = f"{tmp}/ts"; os.mkfifo(ts)
    env = dict(os.environ, DBX_SYS=f"{tmp}/systs", DBX_POLL="0.1", DBX_TS_RANGE_0="0,2880", DBX_TS_RANGE_1="0,1800",
               DBX_TS_RANGE_53="0,2880", DBX_TS_RANGE_54="0,1800")
    p = subprocess.Popen([sys.executable, "-I", f"{VM}/handover.py", "--qmp", f"{tmp}/qmpts.sock", "--state", state,
                          "--guest", "windows", "--usb", "none", "--touchscreen", ts], env=env, stderr=open(f"{tmp}/ts.log", "w"))
    w = os.open(ts, os.O_WRONLY)
    try:
        wait(lambda: qmp.named("qmp_capabilities"))
        os.write(w, ev(1, 0x14a, 1) + ev(3, 0x35, 1440) + ev(3, 0x36, 900) + ev(3, 0, 1440) + ev(3, 1, 900) + ev(0, 0, 0)
                 + ev(1, 0x14a, 0) + ev(0, 0, 0))
        evs = lambda: [e for c in qmp.named("input-send-event") for e in c["arguments"]["events"]]
        check("touch screen: the finger's spot goes to the guest's tablet (middle of the screen = 16383)",
              wait(lambda: any(e["type"] == "abs" and e["data"]["axis"] == "x" and e["data"]["value"] == 16383 for e in evs()))
              )
        check("  one x and one y per touch (the MT and single-touch axes aren't sent twice)",
              sum(e["type"] == "abs" and e["data"]["axis"] == "x" for e in qmp.named("input-send-event")[0]["arguments"]["events"]) == 1)
        check("  touching holds the left button, lifting lets go",
              wait(lambda: [e["data"]["down"] for e in evs() if e["type"] == "btn"] == [True, False]))
    finally:
        qmp.close(); p.kill(); os.close(w)

if __name__ == "__main__":
    tmp = tempfile.mkdtemp(prefix="dbx-handover-")
    try:
        test_vfct_and_gop(tmp); test_helper(tmp); test_desktop_mode(tmp); test_windows_sleep(tmp)
        test_screen_check(tmp); test_usb_flags(tmp); test_lid_and_battery(tmp); test_install_usb(tmp); test_hotkeys(tmp); test_touchscreen(tmp); test_real_qemu(tmp)
    finally:
        os.environ.get("KEEP") or shutil.rmtree(tmp, ignore_errors=True)
    print("\n" + (f"{len(FAILS)} FAILED: {FAILS}" if FAILS else "all hand-over checks passed"))
    sys.exit(1 if FAILS else 0)
