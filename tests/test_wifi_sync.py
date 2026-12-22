#!/usr/bin/env python3
"""Tests for scripts/wifi-sync.py: NetworkManager keyfiles in, iwd network files out.  python3 -I tests/test_wifi_sync.py"""
import os, stat, subprocess, sys, tempfile, unittest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SYNC = os.path.join(REPO, "scripts", "wifi-sync.py")


def keyfile(d, name, body):
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, name + ".nmconnection"), "w", encoding="utf-8") as f: f.write(body)


def wifi(ssid, sec="", extra=""):
    return f"[connection]\nid={ssid}\ntype=wifi\n{extra}\n[wifi]\nmode=infrastructure\nssid={ssid}\n\n{sec}"


class T(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(); self.run_dir = os.path.join(self.d, "run"); self.etc = os.path.join(self.d, "etc")
        self.out = os.path.join(self.d, "win")

    def sync(self):
        p = subprocess.run([sys.executable, "-I", SYNC, "--nm", self.run_dir, "--nm", self.etc, "--out", self.out],
                           capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        d = os.path.join(self.out, "wifi")
        def read(n):
            with open(os.path.join(d, n)) as f: return f.read()
        return {n: read(n) for n in os.listdir(d)}, d

    def test_networks_become_iwd_files(self):
        keyfile(self.run_dir, "home", wifi("HomeNet", "[wifi-security]\nkey-mgmt=wpa-psk\npsk=correct horse\n"))
        keyfile(self.run_dir, "wpa3", wifi("Wpa3Net", "[wifi-security]\nkey-mgmt=sae\npsk=s4e-pass\n", "autoconnect=false"))
        keyfile(self.run_dir, "cafe", wifi(r"Cafe\sWiFi"))                                    # open, space in the name
        keyfile(self.etc, "hex", wifi("HexNet", "[wifi-security]\nkey-mgmt=wpa-psk\npsk=" + "ab" * 32 + "\n"))
        keyfile(self.run_dir, "work", wifi("Corp", "[wifi-security]\nkey-mgmt=wpa-eap\n"))      # enterprise: left out
        keyfile(self.run_dir, "keyring", wifi("Locked", "[wifi-security]\nkey-mgmt=wpa-psk\npsk-flags=1\n"))   # no password on disk
        keyfile(self.run_dir, "hotspot", wifi("MyHotspot").replace("mode=infrastructure", "mode=ap"))
        keyfile(self.run_dir, "eth", "[connection]\nid=wired\ntype=ethernet\n")
        files, d = self.sync()
        self.assertEqual(set(files), {"HomeNet.psk", "Wpa3Net.psk", "=" + "Cafe WiFi".encode().hex() + ".open", "HexNet.psk"})
        self.assertIn("Passphrase=correct horse", files["HomeNet.psk"]); self.assertIn("AutoConnect=true", files["HomeNet.psk"])
        self.assertIn("AutoConnect=false", files["Wpa3Net.psk"])
        self.assertIn("PreSharedKey=" + "ab" * 32, files["HexNet.psk"])
        self.assertEqual(stat.S_IMODE(os.stat(d).st_mode), 0o700)
        for n in files: self.assertEqual(stat.S_IMODE(os.stat(os.path.join(d, n)).st_mode), 0o600, n)

    def test_forgotten_networks_go_and_hidden_files_stay(self):
        keyfile(self.run_dir, "a", wifi("Keep", "[wifi-security]\nkey-mgmt=wpa-psk\npsk=pass1234\n"))
        keyfile(self.run_dir, "b", wifi("Forget", "[wifi-security]\nkey-mgmt=wpa-psk\npsk=pass1234\n"))
        files, d = self.sync()
        self.assertEqual(set(files), {"Keep.psk", "Forget.psk"})
        os.remove(os.path.join(self.run_dir, "b.nmconnection"))
        with open(os.path.join(d, ".note"), "w") as f: f.write("x")
        files, d = self.sync()
        self.assertEqual(set(files), {"Keep.psk", ".note"})

    def test_a_broken_keyfile_is_skipped(self):
        keyfile(self.run_dir, "bad", "this is not [ an ini file\n\x00")
        keyfile(self.run_dir, "ok", wifi("Fine"))
        files, _ = self.sync()
        self.assertEqual(set(files), {"Fine.open"})


if __name__ == "__main__":
    unittest.main()
