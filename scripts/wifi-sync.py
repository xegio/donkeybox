#!/usr/bin/python3
"""Copy Ubuntu's saved Wi-Fi networks to the Windows/macOS VM volumes, as iwd network files, so the launcher
(the stripped-down Linux that runs one VM from the boot menu) can join the same Wi-Fi.

The files go only onto each VM's encrypted state volume (mounted at /var/lib/donkeybox/<vm>), never onto the
launcher's own unencrypted partition. The launcher reads them after it has unlocked that volume.
Run as root; Ubuntu runs it by itself whenever a saved Wi-Fi network changes (donkeybox-wifi-sync.path).

  wifi-sync.py [--nm DIR] [--out DIR ...]      (defaults: NetworkManager's connections -> every mounted VM state)
"""
import argparse
import configparser
import glob
import os
import re
import sys

# Ubuntu 24.04 saves networks through netplan (/etc/netplan/90-NM-*.yaml): the connection files NetworkManager really
# uses are then made in /run. The /etc folder holds only ones written there by hand or by an older system.
NM = ["/run/NetworkManager/system-connections", "/etc/NetworkManager/system-connections"]
STATES = ["/var/lib/donkeybox/win", "/var/lib/donkeybox/mac"]


def iwd_name(ssid, kind):
    # iwd: plain names for simple SSIDs, "=<hex>" for anything else (spaces, unicode, punctuation).
    if re.fullmatch(r"[A-Za-z0-9_-]{1,32}", ssid):
        return f"{ssid}.{kind}"
    return "=" + ssid.encode().hex() + f".{kind}"


def unescape(s):
    # Key files write some characters as \s, \t, \;, \\ ... iwd reads the same escapes, so passwords go over as they are;
    # the network name becomes a file name and needs the real characters.
    return re.sub(r"\\(.)", lambda m: {"s": " ", "t": "\t", "n": "\n", "r": "\r"}.get(m[1], m[1]), s)


def networks(nm_dirs):
    for path in sorted(p for d in nm_dirs for p in glob.glob(os.path.join(d, "*.nmconnection"))):
        c = configparser.ConfigParser(interpolation=None, strict=False)
        try:
            c.read(path, encoding="utf-8")
        except (configparser.Error, UnicodeDecodeError):
            continue
        if c.get("connection", "type", fallback="") not in ("wifi", "802-11-wireless"):
            continue
        ssid = unescape(c.get("wifi", "ssid", fallback=""))
        if not ssid or c.get("wifi", "mode", fallback="infrastructure") != "infrastructure":
            continue
        auto = c.get("connection", "autoconnect", fallback="true").lower() != "false"
        mgmt = c.get("wifi-security", "key-mgmt", fallback="")
        if mgmt in ("wpa-psk", "sae"):
            psk = c.get("wifi-security", "psk", fallback="")
            if not psk:
                continue   # password kept in the user's keyring, not on disk: nothing to copy
            key = "PreSharedKey" if re.fullmatch(r"[0-9a-fA-F]{64}", psk) else "Passphrase"
            yield iwd_name(ssid, "psk"), f"[Security]\n{key}={psk}\n\n[Settings]\nAutoConnect={str(auto).lower()}\n"
        elif mgmt == "":
            yield iwd_name(ssid, "open"), f"[Settings]\nAutoConnect={str(auto).lower()}\n"
        # WPA-Enterprise (certificates) is left out on purpose.


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--nm", action="append")
    ap.add_argument("--out", action="append")
    a = ap.parse_args()
    outs = a.out or [s for s in STATES if os.path.ismount(s)]
    nets = list(networks(a.nm or NM))
    for state in outs:
        d = os.path.join(state, "wifi")
        os.makedirs(d, mode=0o700, exist_ok=True)
        os.chmod(d, 0o700)
        keep = set()
        for name, body in nets:
            keep.add(name)
            tmp = os.path.join(d, "." + name + ".tmp")
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w") as f:
                f.write(body)
            os.replace(tmp, os.path.join(d, name))
        for old in os.listdir(d):   # networks Ubuntu has forgotten
            if old not in keep and not old.startswith("."):
                os.remove(os.path.join(d, old))
        print(f"{state}: {len(nets)} Wi-Fi network(s)")
    if not outs:
        print("No VM volume mounted: nothing to update.", file=sys.stderr)


if __name__ == "__main__":
    main()
