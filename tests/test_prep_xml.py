#!/usr/bin/env python3
"""Tests for scripts/prep_xml.py, the answer-file preparer for the Windows VM.  python3 -I tests/test_prep_xml.py
Checks the sample answer file comes out well-formed, with unique step numbers, every specialize command under
Windows setup's 259-character limit, no change on a second pass, and the refusals (product key, missing password)."""
import base64, os, subprocess, sys, tempfile, unittest, xml.etree.ElementTree as ET

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PREP = os.path.join(REPO, "scripts", "prep_xml.py")
FRAG = os.path.join(REPO, "windows", "disk-layout.fragment.xml")
SAMPLE = os.path.join(REPO, "windows", "autounattend.sample.xml")
NS = "{urn:schemas-microsoft-com:unattend}"
MINI = ('<?xml version="1.0" encoding="utf-8"?><unattend xmlns="urn:schemas-microsoft-com:unattend" '
        'xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State"><settings pass="windowsPE">'
        '<component name="Microsoft-Windows-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" '
        'language="neutral" versionScope="nonSxS"><UserData><AcceptEula>true</AcceptEula></UserData></component></settings>'
        '<settings pass="oobeSystem"><component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" '
        'publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"><OOBE><HideOnlineAccountScreens>false'
        '</HideOnlineAccountScreens></OOBE><UserAccounts><LocalAccounts><LocalAccount wcm:action="add"><Name>beast</Name>'
        '<Password><Value>@@DONKEYBOX_PASSWORD_B64@@</Value><PlainText>false</PlainText></Password></LocalAccount>'
        '</LocalAccounts></UserAccounts></component></settings></unattend>')


def prep(src_text, env=None):
    d = tempfile.mkdtemp(); src, dst = os.path.join(d, "in.xml"), os.path.join(d, "out.xml")
    with open(src, "w", encoding="utf-8") as f: f.write(src_text)
    e = {k: v for k, v in os.environ.items() if not k.startswith("DONKEYBOX_")}; e.update(env or {})
    p = subprocess.run([sys.executable, "-I", PREP, src, dst, FRAG], capture_output=True, text=True, env=e)
    out = read(dst) if os.path.exists(dst) else None
    return p, out


def read(path):
    with open(path, encoding="utf-8-sig") as f: return f.read()


class T(unittest.TestCase):
    def check_shape(self, xml):
        t = ET.fromstring(xml.encode())   # well-formed, or this raises
        for group in ("RunSynchronous", "FirstLogonCommands"):
            for g in t.iter(NS + group):
                orders = [o.text for o in g.iter(NS + "Order")]
                self.assertEqual(len(orders), len(set(orders)), f"{group}: step numbers repeat: {orders}")
        for p in t.iter(NS + "Path"):
            self.assertLessEqual(len(p.text), 259, p.text[:60])
        return t

    def test_sample_answer_file(self):
        p, out = prep(read(SAMPLE), {"DONKEYBOX_WIN_PASSWORD": "pw", "DONKEYBOX_WIN_SHUTDOWN": "yes"})
        self.assertEqual(p.returncode, 0, p.stderr)
        t = self.check_shape(out)
        self.assertIn("pnputil.exe /add-driver", out)
        self.assertIn("RealTimeIsUniversal", out)
        self.assertIn("DonkeyBox: power off", out)
        self.assertIn("<SkipAutoActivation>true</SkipAutoActivation>", out)
        p2, out2 = prep(out, {"DONKEYBOX_WIN_PASSWORD": "pw", "DONKEYBOX_WIN_SHUTDOWN": "yes"})
        self.assertEqual(out2, out, "a second pass changed the file")

    def test_minimal_file_gets_disk_layout_password_and_hidden_pages(self):
        p, out = prep(MINI, {"DONKEYBOX_WIN_PASSWORD": "Secr3t!"})
        self.assertEqual(p.returncode, 0, p.stderr)
        self.check_shape(out)
        self.assertIn("<DiskConfiguration>", out); self.assertIn("inserted VM disk layout", p.stdout)
        b64 = base64.b64encode("Secr3t!Password".encode("utf-16-le")).decode()
        self.assertIn(f"<Value>{b64}</Value>", out)
        self.assertNotIn("Secr3t!", out)
        self.assertIn("<HideOnlineAccountScreens>true</HideOnlineAccountScreens>", out)
        self.assertIn("<HideLocalAccountScreen>true</HideLocalAccountScreen>", out)
        self.assertNotIn("DonkeyBox: power off", out)   # only with DONKEYBOX_WIN_SHUTDOWN=yes
        self.assertIn('<settings pass="specialize">', out)

    def test_auto_activation_can_stay_on(self):
        p, out = prep(MINI, {"DONKEYBOX_WIN_PASSWORD": "x", "DONKEYBOX_WIN_AUTO_ACTIVATE": "yes"})
        self.assertNotIn("SkipAutoActivation", out)

    def test_refusals(self):
        p, out = prep(MINI.replace("<AcceptEula>", "<ProductKey><Key>ABCDE-FGHIJ-KLMNO-PQRST-UVWXY</Key></ProductKey><AcceptEula>"),
                      {"DONKEYBOX_WIN_PASSWORD": "x"})
        self.assertNotEqual(p.returncode, 0); self.assertIn("product key", p.stderr); self.assertIsNone(out)
        p, out = prep(MINI)
        self.assertNotEqual(p.returncode, 0); self.assertIn("DONKEYBOX_WIN_PASSWORD", p.stderr)
        p, out = prep(MINI.replace('<settings pass="windowsPE">', '<settings pass="offlineServicing">'), {"DONKEYBOX_WIN_PASSWORD": "x"})
        self.assertNotEqual(p.returncode, 0); self.assertIn("no windowsPE", p.stderr)


if __name__ == "__main__":
    unittest.main()
