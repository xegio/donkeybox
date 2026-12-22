#!/usr/bin/env python3
"""Press Ubuntu installer's "Install" button for DonkeyBox, through the installer's own service.

Waits until the installer has read the autoinstall file and is waiting for confirmation, checks that the
storage plan touches exactly the disk DonkeyBox prepared, then confirms. Anything unexpected: exit 1 and
leave the button to the person at the screen.
Usage: subiquity-confirm.py /dev/nvme0n1 [timeout_seconds]
"""
import http.client, json, socket, sys, time

import os
SOCK = os.environ.get("DBX_SUBIQUITY_SOCK", "/run/subiquity/socket")

class UnixHTTP(http.client.HTTPConnection):
    def __init__(self):
        super().__init__("localhost", timeout=10)
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(10)
        self.sock.connect(SOCK)

def call(method, path):
    c = UnixHTTP()
    try:
        c.request(method, path)
        r = c.getresponse()
        body = r.read()
        return r.status, (json.loads(body) if body.strip() else None)
    finally:
        c.close()

def touched_disks(plan):
    """Paths of the disks the plan writes to: any partition that gets mounted, formatted or wiped."""
    found = set()
    for d in plan.get("disks", []) if isinstance(plan, dict) else []:
        # A disk that gets a new partition table, or is wiped itself, is written to even with nothing mounted on it.
        if d.get("path") and (d.get("preserve") is False and d.get("ptable") or d.get("wipe")):
            found.add(d["path"])
        for p in d.get("partitions", []) or []:
            if not isinstance(p, dict) or p.get("$type", "Partition") not in ("Partition", None):
                continue
            if p.get("mount") or (p.get("format") and not p.get("preserve")) or p.get("wipe"):
                if d.get("path"):
                    found.add(d["path"])
    return found


def main():
    want = sys.argv[1]
    deadline = time.time() + float(sys.argv[2] if len(sys.argv) > 2 else 1800)
    state = None
    while time.time() < deadline:
        try:
            _, st = call("GET", "/meta/status")
            state = (st or {}).get("state")
            if state == "NEEDS_CONFIRMATION":
                break
            if state in ("RUNNING", "POST_WAIT", "POST_RUNNING", "UU_RUNNING", "UU_CANCELLING", "DONE"):
                print(f"installer already past confirmation ({state})"); return 0
        except (OSError, http.client.HTTPException, ValueError):
            pass
        time.sleep(3)
    else:
        print(f"installer never asked for confirmation (last state: {state})"); return 1
    _, plan = call("GET", "/storage/v2")
    if (plan or {}).get("status") not in ("DONE", "done"):
        print(f"storage plan not ready: {(plan or {}).get('status')}"); return 1
    got = touched_disks(plan)
    if got != {want}:
        print(f"storage plan writes to {sorted(got)}, expected only {want}: not confirming"); return 1
    code, _ = call("POST", "/meta/confirm?tty=%22/dev/tty1%22")
    if code != 200:
        print(f"confirm answered HTTP {code}"); return 1
    print(f"confirmed: installing to {want}"); return 0

if __name__ == "__main__":
    sys.exit(main())
