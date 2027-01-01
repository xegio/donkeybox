#!/usr/bin/env python3
"""Rig only: a "Lid Switch" and a touchpad made with uinput inside the outer VM, so the launcher-side code finds them
by name exactly as on the ThinkPad. Commands, one per line on the FIFO given as argument:
lid 1 | lid 0 | swipe | tap | vol (the volume-up key) | bright (brightness up) | touch (a finger tap on the screen)."""
import fcntl, os, struct, sys, time
UI_SET_EVBIT, UI_SET_KEYBIT, UI_SET_ABSBIT, UI_SET_SWBIT, UI_DEV_CREATE = 0x40045564, 0x40045565, 0x40045567, 0x4004556d, 0x5501
EV_SYN, EV_KEY, EV_ABS, EV_SW = 0, 1, 3, 5

def make(name, ev_bits, keys=(), abs_axes=(), sws=()):
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    for e in ev_bits: fcntl.ioctl(fd, UI_SET_EVBIT, e)
    for k in keys: fcntl.ioctl(fd, UI_SET_KEYBIT, k)
    for a in abs_axes: fcntl.ioctl(fd, UI_SET_ABSBIT, a)
    for s in sws: fcntl.ioctl(fd, UI_SET_SWBIT, s)
    absmax = [0] * 64
    for a in abs_axes: absmax[a] = 3000
    dev = name.encode().ljust(80, b"\0") + struct.pack("HHHHi", 3, 0x1234, 0x5678, 1, 0)
    dev += struct.pack("64i", *absmax) + struct.pack("64i", *([0] * 64)) * 3
    os.write(fd, dev); fcntl.ioctl(fd, UI_DEV_CREATE); return fd

def emit(fd, *evs):
    for t, c, v in evs: os.write(fd, struct.pack("llHHi", 0, 0, t, c, v))
    os.write(fd, struct.pack("llHHi", 0, 0, EV_SYN, 0, 0))

lid = make("Lid Switch", [EV_SW], sws=[0])
tp = make("Rig Touchpad", [EV_KEY, EV_ABS], keys=[0x110, 0x14a, 0x145, 0x14d], abs_axes=[0, 1])
keys = make("ThinkPad Extra Buttons", [EV_KEY], keys=[113, 114, 115, 224, 225, 248])
ts = make("Rig TouchScreen", [EV_KEY, EV_ABS], keys=[0x14a], abs_axes=[0, 1])
print("fakeinput: Lid Switch, Rig Touchpad, ThinkPad Extra Buttons and Rig TouchScreen created", flush=True)
while True:
    with open(sys.argv[1]) as f:
        for line in f:
            cmd = line.split()
            if not cmd: continue
            if cmd[0] == "lid": emit(lid, (EV_SW, 0, int(cmd[1])))
            elif cmd[0] == "swipe":
                emit(tp, (EV_KEY, 0x14a, 1), (EV_KEY, 0x145, 1), (EV_ABS, 0, 1000), (EV_ABS, 1, 1000))
                for x in range(1000, 1600, 50): emit(tp, (EV_ABS, 0, x)); time.sleep(0.02)
                emit(tp, (EV_KEY, 0x14a, 0), (EV_KEY, 0x145, 0))
            elif cmd[0] == "tap":
                emit(tp, (EV_KEY, 0x14a, 1), (EV_KEY, 0x145, 1)); emit(tp, (EV_KEY, 0x14a, 0), (EV_KEY, 0x145, 0))
            elif cmd[0] in ("vol", "bright"):
                k = 115 if cmd[0] == "vol" else 225
                emit(keys, (EV_KEY, k, 1)); emit(keys, (EV_KEY, k, 0))
            elif cmd[0] == "touch":
                emit(ts, (EV_ABS, 0, 1500), (EV_ABS, 1, 1500), (EV_KEY, 0x14a, 1)); time.sleep(0.05)
                emit(ts, (EV_KEY, 0x14a, 0))
            print("fakeinput:", line.strip(), flush=True)
