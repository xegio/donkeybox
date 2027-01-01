#!/usr/bin/env python3
"""DonkeyBox hand-over helper: runs next to one VM's QEMU and gives the guest what QEMU can't take on its own.

  * USB hot-plug: a USB device plugged into an outside port goes to the guest (QMP device_add usb-host), and comes
    back out when unplugged. Launcher mode: every outside device. Desktop mode (--usb drives): only USB drives
    plugged in after the VM started, and never one Ubuntu has mounted.
  * Touchpad: the I2C touchpad can't be handed over as a device, so its finger movements become mouse movements,
    tap-to-click, two-finger tap = right click, two-finger scroll (QMP input-send-event). The keyboard and TrackPoint
    go straight to QEMU (input-linux objects in run-*.sh); they need no help.
  * Lid, sleep and hibernation: lid closed -> the guest sleeps (Windows: through its guest agent; macOS, or no agent:
    the VM is paused), then the laptop itself sleeps when that is allowed. Lid opened / laptop awake -> the guest wakes.
    A guest that goes to sleep by itself (Start > Sleep) puts the laptop to sleep too. Battery nearly empty -> Windows
    hibernates (macOS shuts down), so nothing is lost.
  * Black screen (--screen-check, the launcher with the Radeon handed over): Windows is asked through its guest agent
    how many screens it drives. None for a few minutes -> Windows is shut down and STATE/no-screen written, so the
    launcher falls back to the virtual screen. No answer at all proves nothing (the power button is the way out then).
  * Every QMP event goes to a log; the last shutdown's reason goes to STATE/last-shutdown (run-windows.sh restarts
    the VM after a guest restart when the GPU is handed over: see the reset workaround there).

Usage: handover.py --qmp SOCK --state DIR --guest windows|macos [--qga SOCK] [--usb all|drives|none]
                   [--touchpad /dev/input/eventN] [--lid /dev/input/eventN] [--host-suspend yes|no]
                   [--battery-hibernate PERCENT] [--battery-warn PERCENT] [--battery-wake MINUTES]
                   [--lid-off hibernate|none] [--mode gpu|virtual|desktop] [--internal VID:PID,...]
                   [--screen-check yes|no]
Test hooks (env): DBX_SYS (fake sysfs), DBX_SUSPEND_CMD (instead of systemctl suspend), DBX_POLL (seconds),
  DBX_SCREEN_BOOT_WAIT / DBX_SCREEN_GRACE / DBX_SCREEN_POLL / DBX_SCREEN_QUIT_WAIT (seconds),
  DBX_SCREEN_FAKE (a host file holding the screen count, instead of asking Windows: the cloud rig).
"""
import argparse, fcntl, json, os, select, socket, struct, subprocess, sys, threading, time

SYS = os.environ.get("DBX_SYS", "/sys")
POLL = float(os.environ.get("DBX_POLL", "1"))
EV_FMT = "llHHi"; EV_SIZE = struct.calcsize(EV_FMT)
EV_SYN, EV_KEY, EV_ABS, EV_SW = 0, 1, 3, 5
BTN_LEFT, BTN_RIGHT, BTN_MIDDLE = 0x110, 0x111, 0x112
BTN_TOUCH, BTN_TOOL_FINGER, BTN_TOOL_DOUBLETAP, BTN_TOOL_TRIPLETAP = 0x14a, 0x145, 0x14d, 0x14e
ABS_X, ABS_Y, ABS_MT_SLOT, ABS_MT_POSITION_X, ABS_MT_POSITION_Y, ABS_MT_TRACKING_ID = 0, 1, 0x2f, 0x35, 0x36, 0x39
SW_LID = 0
EVIOCGRAB = 0x40044590

def log(msg):
    print(time.strftime("%F %T ") + msg, file=sys.stderr, flush=True)

# ---------------------------------------------------------------------------------------------------------------------
class QMP:
    """One QMP connection; events are handed to a callback from a reader thread."""
    def __init__(self, path, on_event):
        self.path, self.on_event, self.lock = path, on_event, threading.Lock()
        self.replies, self.cv, self.sock, self.closed = [], threading.Condition(), None, False

    def connect(self, wait=30):
        end = time.time() + wait
        while True:
            try:
                s = socket.socket(socket.AF_UNIX); s.connect(self.path); break
            except OSError:
                if time.time() > end: raise
                time.sleep(0.2)
        self.sock, self.f = s, s.makefile("rw")
        json.loads(self.f.readline())                       # greeting
        threading.Thread(target=self._reader, daemon=True).start()
        self.cmd("qmp_capabilities")

    def _reader(self):
        try:
            self._read_all()
        except OSError:
            pass
        self.closed = True
        with self.cv: self.replies.append({"error": {"desc": "QMP closed"}}); self.cv.notify_all()

    def _read_all(self):
        for line in self.f:
            try: m = json.loads(line)
            except ValueError: continue
            if "event" in m:
                self.on_event(m)
            else:
                with self.cv: self.replies.append(m); self.cv.notify_all()

    def cmd(self, name, timeout=10, **args):
        if self.closed: return {"error": {"desc": "QMP closed"}}
        with self.lock:
            msg = {"execute": name}
            if args: msg["arguments"] = args
            with self.cv:
                self.replies.clear()
                self.f.write(json.dumps(msg) + "\n"); self.f.flush()
                if not self.cv.wait_for(lambda: self.replies, timeout): return {"error": {"desc": "timeout"}}
                return self.replies.pop(0)

class QGA:
    """QEMU guest agent (Windows: installed with the VirtIO guest tools). Each call opens the socket afresh."""
    def __init__(self, path): self.path = path
    def call(self, name, timeout=5, expect_reply=True, **args):
        if not self.path: return None
        try:
            s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(self.path)
            f = s.makefile("rw")
            sync = int(time.time()) & 0xffff
            f.write(json.dumps({"execute": "guest-sync", "arguments": {"id": sync}}) + "\n"); f.flush()
            while json.loads(f.readline()).get("return") != sync: pass
            m = {"execute": name}
            if args: m["arguments"] = args
            f.write(json.dumps(m) + "\n"); f.flush()
            r = json.loads(f.readline()) if expect_reply else {"return": {}}
            s.close(); return r
        except (OSError, ValueError):
            return None
    def alive(self):   # Windows answers in milliseconds; DBX_QGA_TIMEOUT for slow test rigs
        r = self.call("guest-ping", timeout=float(os.environ.get("DBX_QGA_TIMEOUT", "5"))); return bool(r) and "return" in r

# ---------------------------------------------------------------------------------------------------------------------
def rd(path, default=""):
    try:
        with open(path) as f: return f.read().strip()
    except OSError: return default

def usb_devices():
    """{sysfs name: info} for real devices (not root hubs, not interfaces)."""
    out, base = {}, os.path.join(SYS, "bus/usb/devices")
    for n in sorted(os.listdir(base)) if os.path.isdir(base) else []:
        d = os.path.join(base, n)
        if ":" in n or n.startswith("usb") or not os.path.exists(os.path.join(d, "idVendor")): continue
        ifc = set()
        for sub in os.listdir(d):
            if ":" in sub: ifc.add(rd(os.path.join(d, sub, "bInterfaceClass")))
        out[n] = dict(vid=rd(d + "/idVendor"), pid=rd(d + "/idProduct"), cls=rd(d + "/bDeviceClass"),
                      ifc=ifc, removable=rd(d + "/removable", "unknown"), bus=rd(d + "/busnum"),
                      addr=rd(d + "/devnum"), name=rd(d + "/product", "USB device"), path=d)
    return out

SKIP_DISKS = set()                                       # --skip-disk: disks QEMU itself reads (the stick's installer)

def mounted_on_host(dev):
    """True when Ubuntu (or the launcher) is using a disk of this USB device: a partition mounted, or held by
    dm-crypt / LVM / RAID (the rehearsal drive the launcher runs from, an open LUKS volume), or a disk QEMU reads
    itself (--skip-disk). Such a device is never handed over."""
    disks, parts = [], []
    for root, dirs, _ in os.walk(dev["path"]):
        if os.path.basename(root) == "block":
            disks += dirs
            for d in dirs: parts += [x for x in os.listdir(os.path.join(root, d)) if x.startswith(d)]
    if not disks: return False
    if SKIP_DISKS & set(disks): return True
    names = disks + parts
    mounts = rd("/proc/mounts") if SYS == "/sys" else rd(os.path.join(SYS, "mounts"))
    import re
    pat = re.compile(r"^/dev/(%s)(p?[0-9]+)?$" % "|".join(re.escape(b) for b in names))
    if any(pat.match(line.split(" ")[0]) for line in mounts.splitlines() if line): return True
    for b in names:
        h = os.path.join(SYS, "class/block", b, "holders")
        if os.path.isdir(h) and os.listdir(h): return True
    return False

class USBHotplug:
    def __init__(self, qmp, mode, internal):
        self.qmp, self.mode, self.internal = qmp, mode, set(internal)
        self.passed = {}                              # sysfs name -> QEMU device id
        self.start = set(usb_devices())               # what was plugged in before the VM started
        self.skipped = set(); self.noted = set()

    def wanted(self, n, d):
        if d["cls"] == "09": return False             # hubs stay; what's behind them is handled one by one
        if f"{d['vid']}:{d['pid']}" in self.internal: return False   # already given at start (run-*.sh)
        if self.mode == "drives":                     # Ubuntu desktop: only USB drives plugged in while the VM runs
            return "08" in d["ifc"] and n not in self.start and not mounted_on_host(d)
        if self.mode == "install":                    # the macOS install: every USB drive Ubuntu isn't using, also
            if "08" not in d["ifc"]: return False     # one plugged in first (Migration Assistant's backup)
            if mounted_on_host(d):
                if n not in self.noted:
                    self.noted.add(n); log(f"USB {d['name']} is in use by Ubuntu (mounted): eject it in Files and it goes to the guest")
                return False
            return True
        # The laptop's own fingerprint reader, cameras, Bluetooth: in --internal (hostdev.sh picks them by kind, not by
        # the port flags, which nobody has read on this laptop). Anything else goes, even on a port flagged "fixed".
        if d["removable"] == "unknown" and n in self.start and "08" not in d["ifc"]: return False
        return not mounted_on_host(d)

    def scan(self):
        if self.mode == "none": return
        now = usb_devices()
        for n, d in now.items():
            if n in self.passed or n in self.skipped or not self.wanted(n, d): continue
            qid = "dbxusb-" + n.replace(".", "_").replace("-", "_")
            r = self.qmp.cmd("device_add", driver="usb-host", id=qid, bus="dbxxhci.0",
                             hostbus=int(d["bus"] or 0), hostaddr=int(d["addr"] or 0))
            if "error" in r:
                log(f"USB {d['name']} ({d['vid']}:{d['pid']}) NOT handed over: {r['error'].get('desc')}")
                self.skipped.add(n)
            else:
                log(f"USB {d['name']} ({d['vid']}:{d['pid']}) handed to the guest as {qid}")
                self.passed[n] = qid
        for n in [n for n in self.passed if n not in now]:
            qid = self.passed.pop(n)
            r = self.qmp.cmd("device_del", id=qid)
            log(f"USB {n} unplugged: {qid} removed from the guest ({'ok' if 'return' in r else r['error'].get('desc')})")
        self.skipped &= set(now)

# ---------------------------------------------------------------------------------------------------------------------
class Touchpad:
    """Touchpad fingers -> mouse. One finger moves, a short tap clicks, two fingers scroll, two-finger tap or a
    two-finger press = right click. QEMU sends them to its active mouse, which ensure_mouse() makes the USB one."""
    TAP_S, TAP_MOVE = 0.18, 30

    def __init__(self, path, qmp, grab=True):
        self.fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
        if grab:
            try: fcntl.ioctl(self.fd, EVIOCGRAB, 1)   # the host (cage) no longer sees the touchpad
            except OSError: pass
        self.qmp = qmp
        self.x = self.y = None; self.fingers = 0; self.max_fingers = 0
        self.down_at = 0.0; self.moved = 0; self.scroll = 0.0
        self.pend = {"x": 0, "y": 0}; self.btns = []
        self.res = self._resolution()

    def _resolution(self):
        """Units per mm from the device (EVIOCGABS), so speed is the same on any touchpad. Default ~ 12/mm."""
        try:
            buf = bytearray(24); fcntl.ioctl(self.fd, 0x80184540 + ABS_X, buf)
            r = struct.unpack("iiiiii", buf)[5]
            return r or 12
        except OSError: return 12

    def feed(self, raw):
        for i in range(0, len(raw) - EV_SIZE + 1, EV_SIZE):
            _, _, t, c, v = struct.unpack_from(EV_FMT, raw, i); self.event(t, c, v)

    def event(self, t, c, v):
        if t == EV_KEY:
            if c in (BTN_TOOL_FINGER, BTN_TOOL_DOUBLETAP, BTN_TOOL_TRIPLETAP):
                n = {BTN_TOOL_FINGER: 1, BTN_TOOL_DOUBLETAP: 2, BTN_TOOL_TRIPLETAP: 3}[c]
                if v: self.fingers = n; self.max_fingers = max(self.max_fingers, n)
                elif self.fingers == n: self.fingers = 0
                self.x = self.y = None
            elif c == BTN_TOUCH:
                if v: self.down_at, self.moved, self.max_fingers = time.time(), 0, max(self.max_fingers, 1)
                else:
                    if time.time() - self.down_at < self.TAP_S and self.moved < self.TAP_MOVE:
                        b = "right" if self.max_fingers >= 2 else "left"
                        self.btns += [(b, True), (b, False)]
                    self.max_fingers = 0; self.x = self.y = None
            elif c in (BTN_LEFT, BTN_RIGHT, BTN_MIDDLE):   # clickpad press, or the TrackPoint's buttons
                b = {BTN_LEFT: "left", BTN_RIGHT: "right", BTN_MIDDLE: "middle"}[c]
                if c == BTN_LEFT and self.fingers >= 2: b = "right"
                self.btns.append((b, bool(v)))
        elif t == EV_ABS and c in (ABS_X, ABS_Y):
            axis = "x" if c == ABS_X else "y"
            last = self.x if axis == "x" else self.y
            if last is not None:
                d = v - last; self.moved += abs(d)
                if self.fingers >= 2:
                    if axis == "y": self.scroll += d
                else:
                    self.pend[axis] += d
            if axis == "x": self.x = v
            else: self.y = v
        elif t == EV_SYN:
            self.flush()

    def flush(self):
        ev = []
        scale = 25.0 / self.res                            # about 25 screen pixels per mm of finger travel
        for axis in ("x", "y"):
            d = self.pend[axis]
            if d:
                speed = 1.0 + min(abs(d) * scale / 20.0, 1.5)   # a little acceleration for fast swipes
                px = int(round(d * scale * speed))
                if px: ev.append({"type": "rel", "data": {"axis": axis, "value": px}}); self.pend[axis] = 0
        step = 3 * self.res                                # one wheel notch per ~3 mm of two-finger travel
        while abs(self.scroll) >= step:
            b = "wheel-up" if self.scroll > 0 else "wheel-down"   # natural scrolling (like a Mac and Windows 11): fingers up = page down
            ev += [{"type": "btn", "data": {"down": True, "button": b}}, {"type": "btn", "data": {"down": False, "button": b}}]
            self.scroll -= step if self.scroll > 0 else -step
        for b, down in self.btns:
            ev.append({"type": "btn", "data": {"down": down, "button": b}})
        self.btns = []
        if ev:
            self.qmp.cmd("input-send-event", events=ev)   # device=... needs a QEMU screen; the GPU mode has none

def ensure_mouse(qmp):
    """QEMU's active mouse starts as the PS/2 one, which macOS has no driver for. Make it the USB mouse (both guests
    drive that one). Checked again now and then: a guest re-plugging its USB can change it back."""
    r = qmp.cmd("human-monitor-command", **{"command-line": "info mice"})
    txt = r.get("return", "") if isinstance(r, dict) else ""
    if not isinstance(txt, str): return False
    for line in txt.splitlines():
        if "HID Mouse" in line:
            if not line.lstrip().startswith("*"):
                n = line.split("#")[1].split(":")[0]
                qmp.cmd("human-monitor-command", **{"command-line": f"mouse_set {n}"})
                log(f"touchpad -> the guest's USB mouse (QEMU mouse #{n})")
            return True
    return False

class Touchscreen:
    """The OLED's touch screen (I2C HID, like the touchpad: not passable as a device). A finger's position becomes the
    guest's tablet pointer (absolute, 0-32767 like QEMU's usb-tablet), touching = left button held. One finger only:
    no pinch or swipe gestures in the guest. Grabbed, so the launcher itself never sees it."""
    def __init__(self, path, qmp, grab=True):
        self.fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK); self.qmp = qmp
        if grab:
            try: fcntl.ioctl(self.fd, EVIOCGRAB, 1)
            except OSError: pass
        self.rng = {ax: self._range(ax) for ax in (ABS_X, ABS_Y, ABS_MT_POSITION_X, ABS_MT_POSITION_Y)}
        self.x = self.y = None; self.down = False; self.pend = []; self.warned = False

    def _range(self, ax):
        env = os.environ.get(f"DBX_TS_RANGE_{ax}")                    # tests: "min,max"
        if env: lo, hi = env.split(","); return int(lo), int(hi)
        try:
            buf = bytearray(24); fcntl.ioctl(self.fd, 0x80184540 + ax, buf)
            _, lo, hi, _, _, _ = struct.unpack("iiiiii", buf); return (lo, hi) if hi > lo else (0, 4095)
        except OSError: return 0, 4095

    def scale(self, ax, v):
        lo, hi = self.rng[ax]; return max(0, min(32767, (v - lo) * 32767 // max(1, hi - lo)))

    def feed(self, raw):
        for i in range(0, len(raw) - EV_SIZE + 1, EV_SIZE):
            _, _, t, c, v = struct.unpack_from(EV_FMT, raw, i)
            if t == EV_ABS and c in (ABS_X, ABS_MT_POSITION_X):
                self.pend.append({"type": "abs", "data": {"axis": "x", "value": self.scale(c, v)}})
            elif t == EV_ABS and c in (ABS_Y, ABS_MT_POSITION_Y):
                self.pend.append({"type": "abs", "data": {"axis": "y", "value": self.scale(c, v)}})
            elif t == EV_KEY and c == BTN_TOUCH:
                self.down = bool(v); self.pend.append({"type": "btn", "data": {"down": self.down, "button": "left"}})
            elif t == EV_SYN and self.pend:
                # de-duplicate per axis: the MT and single-touch axes both report the same finger
                seen, evs = set(), []
                for e in reversed(self.pend):
                    k = (e["type"], e["data"].get("axis") or e["data"].get("button"))
                    if e["type"] == "abs" and k in seen: continue
                    seen.add(k); evs.append(e)
                evs.reverse(); self.pend = []
                abs_first = [e for e in evs if e["type"] == "abs"] + [e for e in evs if e["type"] == "btn"]
                # No device= here: QEMU refuses it without a display (the Radeon mode has none). The tablet is the
                # only absolute pointer, so positions land there; the click goes to the active mouse, same spot.
                r = self.qmp.cmd("input-send-event", events=abs_first)
                if "error" in r and not self.warned: self.warned = True; log(f"touch screen: QEMU said {r['error'].get('desc')}")

class Hotkeys:
    """The laptop's special keys that don't come through the keyboard QEMU grabs (gap list item 8): brightness (ACPI
    "Video Bus") and the ThinkPad extra buttons. Brightness: with the Radeon handed over the guest owns the panel, so
    Windows is asked to change it (WMI, through its guest agent); on the virtual screen the launcher owns the panel and
    sets its backlight itself. Volume and mute keys arriving here go to the guest as the same keys."""
    KEYS = {113: "audiomute", 114: "volumedown", 115: "volumeup"}
    BR_DOWN, BR_UP, MICMUTE = 224, 225, 248
    PS = ("$m = Get-CimInstance -Namespace root\\wmi -ClassName WmiMonitorBrightnessMethods -ErrorAction SilentlyContinue | "
          "Select-Object -First 1; $b = (Get-CimInstance -Namespace root\\wmi -ClassName WmiMonitorBrightness | "
          "Select-Object -First 1).CurrentBrightness; if ($m) {{ Invoke-CimMethod -InputObject $m -MethodName WmiSetBrightness "
          "-Arguments @{{Timeout=1; Brightness=[Math]::Max(0,[Math]::Min(100,$b + ({step})))}} | Out-Null }}")

    def __init__(self, qmp, qga, guest, panel):
        self.qmp, self.qga, self.guest, self.panel = qmp, qga, guest, panel

    def feed(self, raw):
        for i in range(0, len(raw) - EV_SIZE + 1, EV_SIZE):
            _, _, t, c, v = struct.unpack_from(EV_FMT, raw, i)
            if t == EV_KEY and v in (1, 2): self.key(c)

    def key(self, code):
        if code in self.KEYS:
            self.qmp.cmd("send-key", keys=[{"type": "qcode", "data": self.KEYS[code]}])
            log(f"key {self.KEYS[code]} -> guest")
        elif code in (self.BR_DOWN, self.BR_UP):
            step = 10 if code == self.BR_UP else -10
            if self.panel == "guest":
                if self.guest == "windows" and self.qga.alive():
                    self.qga.call("guest-exec", path="powershell.exe",
                                  arg=["-NoProfile", "-NonInteractive", "-Command", self.PS.format(step=step)])
                    log(f"brightness {step:+d}% -> Windows")
            else:
                self.host_backlight(step)
        elif code == self.MICMUTE:
            log("mic mute key: nothing to send it to yet (QEMU has no mic-mute key)")

    def host_backlight(self, step):
        base = os.path.join(SYS, "class/backlight")
        for b in sorted(os.listdir(base)) if os.path.isdir(base) else []:
            mx = rd(os.path.join(base, b, "max_brightness")); cur = rd(os.path.join(base, b, "brightness"))
            if not (mx.isdigit() and cur.isdigit()): continue
            mx, cur = int(mx), int(cur)
            new = max(max(1, mx // 20), min(mx, cur + mx * step // 100))   # never fully dark
            try:
                with open(os.path.join(base, b, "brightness"), "w") as f: f.write(str(new))
                log(f"brightness {b}: {cur} -> {new} of {mx}")
            except OSError as e: log(f"brightness {b}: {e}")
            return

# ---------------------------------------------------------------------------------------------------------------------
class Power:
    """Lid, guest sleep, laptop sleep, low battery (item 7 of the Dec 31 gap list).

    Lid closed: the guest is locked first (Win+L / Ctrl+Cmd+Q through QEMU's keyboard), so opening the lid always
    shows a password prompt, then it sleeps (Windows S3 through its agent; otherwise the VM is paused). Then:
      - laptop sleep allowed (host_suspend): the laptop sleeps, waking on a timer every wake_min minutes to check the
        battery, and goes back to sleep while the lid stays shut;
      - laptop sleep not allowed (lid_off == "hibernate": Windows with the Radeon, until laptop sleep is proven with
        it): Windows hibernates and the laptop powers off, so it never cooks in a bag. No agent: a clean shut-down.
    Battery: a warning inside Windows at warn_pct, then at battery_pct Windows hibernates (macOS shuts down).
    Every hibernation DonkeyBox starts writes STATE/hibernated (the mode it ran in): run-windows.sh and the launcher
    start that Windows again only in the same mode (the hibernation guard, item 10)."""
    def __init__(self, qmp, qga, guest, host_suspend, battery_pct, state, warn_pct=15, lid_off="none", mode="",
                 wake_min=30):
        self.qmp, self.qga, self.guest, self.host_suspend = qmp, qga, guest, host_suspend
        self.battery_pct, self.state, self.warn_pct, self.lid_off = battery_pct, state, warn_pct, lid_off
        self.mode, self.wake_min = mode, wake_min
        self.how = None                                     # None | "guest" (guest is in S3) | "paused" | "off"
        self.suspend_evt = threading.Event()
        self.lid_closed = False; self.low_done = False; self.warned = False
        self.sleeper = None; self.again = False

    def on_event(self, name, data):
        if name == "SUSPEND":
            self.suspend_evt.set()
            if self.how is None:                            # the guest went to sleep by itself (Start > Sleep)
                self.how = "guest"; log("guest went to sleep by itself")
                self._start_sleeper()
        elif name == "WAKEUP":
            if self.how == "guest": self.how = None

    def lid(self, closed):
        if closed == self.lid_closed: return
        self.lid_closed = closed
        if closed: self.sleep()
        else: self.wake("lid opened")

    def lock(self):
        keys = ["meta_l", "l"] if self.guest == "windows" else ["ctrl", "meta_l", "q"]
        r = self.qmp.cmd("send-key", keys=[{"type": "qcode", "data": k} for k in keys])
        log(f"guest locked ({'+'.join(keys)})" + ("" if "return" in r else f" (QMP: {r['error'].get('desc')})"))
        time.sleep(float(os.environ.get("DBX_LOCK_WAIT", "2")))   # let the lock screen come up before sleeping

    def hibernate(self, why):
        """Windows saves itself to its disk and powers off (QEMU quits, the launcher powers the laptop off)."""
        if self.guest == "windows" and self.qga.alive():
            log(f"{why}: Windows hibernates (saved to its disk, then the laptop powers off)")
            with open(os.path.join(self.state, "hibernated"), "w") as f: f.write((self.mode or "unknown") + "\n")
            self.qga.call("guest-suspend-disk", expect_reply=False)
            self.how = "off"
        else:
            log(f"{why}: shutting the guest down cleanly")
            self.qmp.cmd("system_powerdown")

    def sleep(self):
        if self.how: return
        log("lid closed: locking the guest, then putting it to sleep")
        self.lock()
        if not self.host_suspend and self.lid_off == "hibernate":
            self.hibernate("lid closed, laptop sleep not allowed in this mode"); return
        ok = False
        if self.guest == "windows" and self.qga.alive():
            self.suspend_evt.clear(); self.how = "guest"
            self.qga.call("guest-suspend-ram", expect_reply=False)   # Windows answers nothing: it goes to sleep
            wait = float(os.environ.get("DBX_SLEEP_WAIT", "60"))
            ok = self.suspend_evt.wait(wait)
            log("Windows is asleep (S3)" if ok else f"Windows didn't go to sleep within {wait:.0f} s: pausing the VM instead")
        if not ok:
            r = self.qmp.cmd("stop"); self.how = "paused"
            log("VM paused" + ("" if "return" in r else f" (QMP: {r['error'].get('desc')})"))
        self._start_sleeper()

    def _start_sleeper(self):
        # In its own thread: the main loop must keep reading the lid while the laptop sleeps and wakes.
        if self.sleeper and self.sleeper.is_alive(): self.again = True; return   # it sleeps once more
        self.again = False
        self.sleeper = threading.Thread(target=self._host_sleep_then_wake, daemon=True); self.sleeper.start()

    def _suspend_cmd(self):
        cmd = os.environ.get("DBX_SUSPEND_CMD")
        if cmd: return cmd
        if self.wake_min > 0 and subprocess.call("command -v rtcwake >/dev/null", shell=True) == 0:
            return f"rtcwake -m mem -s {self.wake_min * 60}"   # blocks until the laptop is awake again
        return "systemctl suspend"

    def _host_sleep_then_wake(self):
        if not self.host_suspend:
            log("laptop stays awake (host sleep is off for this mode: see LID_HOST_SUSPEND)"); return
        while True:
            cmd = self._suspend_cmd()
            log(f"laptop going to sleep ({cmd})")
            t0 = time.time()
            rc = subprocess.call(cmd, shell=True)
            while time.time() - t0 < 2: time.sleep(0.2)    # systemctl suspend returns at once; resume shows as time
            log(f"laptop sleep command ended (rc {rc})")
            time.sleep(float(os.environ.get("DBX_WAKE_SETTLE", "1")))   # the lid event, if any, lands first
            if self.again and self.how == "guest":         # the guest went to sleep again meanwhile
                self.again = False; continue
            if not self.lid_closed or self.how is None:
                if self.how not in (None, "off"): self.wake("laptop woke up")
                return
            if not (cmd.startswith("rtcwake") or os.environ.get("DBX_SUSPEND_LOOP")):
                return                                     # no timer: only the lid or the power button wakes it
            if self.battery(asleep=True): return           # low: the guest was woken and saved
            log("lid still closed: back to sleep")

    def wake(self, why):
        if self.how == "guest":
            r = self.qmp.cmd("system_wakeup"); log(f"{why}: waking the guest ({'ok' if 'return' in r else r['error'].get('desc')})")
        elif self.how == "paused":
            r = self.qmp.cmd("cont"); log(f"{why}: VM running again ({'ok' if 'return' in r else r['error'].get('desc')})")
        if self.how != "off": self.how = None

    def reading(self):
        base = os.path.join(SYS, "class/power_supply")
        for b in sorted(os.listdir(base)) if os.path.isdir(base) else []:
            p = os.path.join(base, b)
            if rd(p + "/type") != "Battery": continue
            cap, st = rd(p + "/capacity"), rd(p + "/status")
            if cap.isdigit(): return int(cap), st
        return None, ""

    def warn(self, cap):
        self.warned = True
        msg = f"Battery {cap}%. Plug the charger in: at {self.battery_pct}% DonkeyBox saves Windows and powers the laptop off."
        if self.guest == "windows" and self.qga.alive():
            self.qga.call("guest-exec", path="msg.exe", arg=["*", "/TIME:120", msg])
            log(f"battery {cap}%: warning shown in Windows")
        else:
            log(f"battery {cap}%: low (macOS shows its own battery warning only once it sees the battery: item 8)")

    def battery(self, asleep=False):
        """Returns True when the low-battery action ran."""
        if self.low_done or self.battery_pct <= 0 or self.how == "off": return False
        cap, st = self.reading()
        if cap is None: return False
        if st != "Discharging":
            if cap > self.warn_pct: self.warned = False
            return False
        if cap <= self.battery_pct:
            self.low_done = True
            if self.how: self.wake("battery low")
            if self.how == "guest" and self.guest == "windows":
                self.suspend_evt.clear()
                for _ in range(30):                        # Windows takes a moment to answer after S3
                    if self.qga.alive(): break
                    time.sleep(1)
            self.hibernate(f"battery {cap}%")
            return True
        if cap <= self.warn_pct and not self.warned and not asleep and not self.how:
            self.warn(cap)
        return False

class ScreenCheck(threading.Thread):
    """Is Windows driving a screen? With the Radeon handed over nothing else can tell: QEMU runs on happily while the
    laptop shows black. Also notes (STATE/qga-seen) that this Windows has a guest agent at all (handover-check and
    the logs use it)."""
    PS = ("$n = @(Get-CimInstance -Namespace root\\wmi -ClassName WmiMonitorBasicDisplayParams -ErrorAction "
          "SilentlyContinue | Where-Object Active).Count; 'DBX-SCREEN ' + $n")
    def __init__(self, qmp, qga, power, state, enabled):
        super().__init__(daemon=True)
        self.qmp, self.qga, self.power, self.state, self.enabled = qmp, qga, power, state, enabled
        self.seen_file = os.path.join(state, "qga-seen")
        self.verdict = None                                 # None | "ok" | "no-screen" | "unknown"
        e = lambda k, d: float(os.environ.get(k, d))
        self.boot_wait, self.grace = e("DBX_SCREEN_BOOT_WAIT", "600"), e("DBX_SCREEN_GRACE", "180")
        self.poll, self.quit_wait = e("DBX_SCREEN_POLL", "15"), e("DBX_SCREEN_QUIT_WAIT", "120")

    def screens(self):
        fake = os.environ.get("DBX_SCREEN_FAKE")
        if fake:
            v = rd(fake); return int(v) if v.isdigit() else None
        r = self.qga.call("guest-exec", timeout=30, path="powershell.exe", **{"capture-output": True,
                          "arg": ["-NoProfile", "-NonInteractive", "-Command", self.PS]})
        pid = (r or {}).get("return", {}).get("pid")
        if pid is None: return None
        for _ in range(30):
            st = (self.qga.call("guest-exec-status", timeout=10, pid=pid) or {}).get("return", {})
            if st.get("exited"):
                import base64
                out = base64.b64decode(st.get("out-data", "")).decode(errors="replace")
                for w in out.split("DBX-SCREEN ")[1:]:
                    if w.strip().split()[0].isdigit(): return int(w.strip().split()[0])
                return None
            time.sleep(2)
        return None

    def run(self):
        had_agent = os.path.exists(self.seen_file)
        if self.enabled:
            log("black-screen check on" + ("" if had_agent else " (no guest agent seen in this Windows before)"))
        t0 = time.time(); alive_at = None; zero_since = None; agent_logged = False
        while not self.qmp.closed:
            if self.power.how:                              # asleep: nothing to ask
                time.sleep(self.poll); continue
            alive = self.qga.alive()
            if alive and not agent_logged:
                agent_logged = True; log("guest agent answered")
            if alive and not os.path.exists(self.seen_file):
                open(self.seen_file, "w").write(time.strftime("%F %T") + "\n")
            hib = os.path.join(self.state, "hibernated")
            if alive and os.path.exists(hib) and not self.power.how:   # Windows is up again: resumed or rebooted
                os.unlink(hib); log("Windows answers again: hibernation marker cleared")
            if not self.enabled:
                if alive: return
                time.sleep(self.poll); continue
            now = time.time()
            if alive:
                alive_at = alive_at or now
                n = self.screens()
                if n and n > 0:
                    self.verdict = "ok"; log(f"black-screen check: Windows drives {n} screen(s)"); return
                if n == 0:
                    zero_since = zero_since or now
                    if now - zero_since >= self.grace:
                        return self.no_screen(f"Windows has drawn on no screen for {now - zero_since:.0f} s")
                elif now - alive_at >= self.grace + self.boot_wait:
                    self.verdict = "unknown"; log("black-screen check: Windows doesn't say how many screens it has: giving up"); return
            elif alive_at is None and now - t0 >= self.boot_wait and self.verdict is None:
                # No answer proves nothing (Windows installing updates before sign-in runs no services for a long
                # time): never shut it down for that. Keep asking; the power button pressed 3 times gets out.
                self.verdict = "waiting"; log(f"black-screen check: no answer from Windows' guest agent after {now - t0:.0f} s: still waiting")
            time.sleep(self.poll)

    def no_screen(self, why):
        self.verdict = "no-screen"
        log(f"black screen: {why}. Shutting Windows down; the launcher switches to the virtual screen")
        with open(os.path.join(self.state, "no-screen"), "w") as f: f.write(why + "\n")
        self.qmp.cmd("system_powerdown")
        end = time.time() + self.quit_wait
        while time.time() < end and not self.qmp.closed: time.sleep(1)
        if not self.qmp.closed:
            log(f"Windows still running after {self.quit_wait:.0f} s: stopping the VM"); self.qmp.cmd("quit")

# ---------------------------------------------------------------------------------------------------------------------
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--qmp", required=True); ap.add_argument("--state", required=True)
    ap.add_argument("--guest", choices=["windows", "macos"], required=True)
    ap.add_argument("--qga", default=""); ap.add_argument("--usb", default="all", choices=["all", "drives", "install", "none"])
    ap.add_argument("--touchpad", default=""); ap.add_argument("--lid", default="")
    ap.add_argument("--host-suspend", default="yes", choices=["yes", "no"])
    ap.add_argument("--battery-hibernate", type=int, default=5)
    ap.add_argument("--battery-warn", type=int, default=15)
    ap.add_argument("--lid-off", default="none", choices=["hibernate", "none"])
    ap.add_argument("--mode", default="", help="gpu | virtual | desktop: written into STATE/hibernated")
    ap.add_argument("--battery-wake", type=int, default=30, help="minutes between battery checks while asleep")
    ap.add_argument("--internal", default="")
    ap.add_argument("--touchscreen", default="", help="/dev/input/eventN: the built-in touch screen")
    ap.add_argument("--hotkeys", default="", help="/dev/input/eventN,...: brightness and extra buttons")
    ap.add_argument("--panel", default="host", choices=["host", "guest"], help="who owns the built-in screen's backlight")
    ap.add_argument("--skip-disk", default="", help="sdX,...: disks QEMU reads itself, never handed over")
    ap.add_argument("--screen-check", default="no", choices=["yes", "no"])
    a = ap.parse_args()
    SKIP_DISKS.update(x for x in a.skip_disk.split(",") if x)

    evlog = open(os.path.join(a.state, "qmp-events.log"), "a")
    power = None
    def on_event(m):
        evlog.write(json.dumps(m) + "\n"); evlog.flush()
        name, data = m.get("event"), m.get("data", {})
        if name == "SHUTDOWN":
            with open(os.path.join(a.state, "last-shutdown"), "w") as f: f.write(data.get("reason", "unknown") + "\n")
        if power: power.on_event(name, data)
    qmp = QMP(a.qmp, on_event); qmp.connect()
    try: os.unlink(os.path.join(a.state, "last-shutdown"))
    except OSError: pass
    power = Power(qmp, QGA(a.qga), a.guest, a.host_suspend == "yes", a.battery_hibernate, a.state,
                  warn_pct=a.battery_warn, lid_off=a.lid_off, mode=a.mode, wake_min=a.battery_wake)
    usb = USBHotplug(qmp, a.usb, [x for x in a.internal.split(",") if x])
    if a.guest == "windows" and a.qga:
        ScreenCheck(qmp, power.qga, power, a.state, a.screen_check == "yes").start()
    log(f"hand-over helper for {a.guest}: USB {a.usb}, touchpad {a.touchpad or 'none'}, lid {a.lid or 'none'}, "
        f"laptop sleep {a.host_suspend}, lid without sleep {a.lid_off}, battery warn {a.battery_warn}% / save {a.battery_hibernate}%")

    fds = {}
    tp = None
    if a.touchpad:
        try: tp = Touchpad(a.touchpad, qmp); fds[tp.fd] = "touchpad"
        except OSError as e: log(f"touchpad {a.touchpad} not usable: {e}")
    if a.lid:
        try:
            lid_fd = os.open(a.lid, os.O_RDONLY | os.O_NONBLOCK); fds[lid_fd] = "lid"
        except OSError as e: log(f"lid switch {a.lid} not usable: {e}")
    ts = None
    if a.touchscreen:
        try: ts = Touchscreen(a.touchscreen, qmp); fds[ts.fd] = "touchscreen"
        except OSError as e: log(f"touch screen {a.touchscreen} not usable: {e}")
    hk = Hotkeys(qmp, power.qga, a.guest, a.panel)
    for path in [x for x in a.hotkeys.split(",") if x]:
        try: fds[os.open(path, os.O_RDONLY | os.O_NONBLOCK)] = "hotkeys"
        except OSError as e: log(f"special keys {path} not usable: {e}")
    if tp: ensure_mouse(qmp)
    next_usb = next_bat = 0.0
    while not qmp.closed:
        r, _, _ = select.select(list(fds), [], [], POLL / 2)
        for fd in r:
            try: raw = os.read(fd, EV_SIZE * 64)
            except BlockingIOError: continue
            if not raw:                                   # a FIFO in the tests: writer gone
                del fds[fd]; continue
            if fds[fd] == "touchpad": tp.feed(raw)
            elif fds[fd] == "hotkeys": hk.feed(raw)
            elif fds[fd] == "touchscreen": ts.feed(raw)
            else:
                for i in range(0, len(raw) - EV_SIZE + 1, EV_SIZE):
                    _, _, t, c, v = struct.unpack_from(EV_FMT, raw, i)
                    if t == EV_SW and c == SW_LID: power.lid(bool(v))
        now = time.time()
        if now >= next_usb: usb.scan(); next_usb = now + POLL
        if now >= next_bat:
            power.battery(); next_bat = now + 30 * POLL
            if tp: ensure_mouse(qmp)
    log("QEMU is gone: hand-over helper stops")

if __name__ == "__main__":
    try: main()
    except (ConnectionError, OSError) as e:
        log(f"hand-over helper: {e}"); sys.exit(1)
