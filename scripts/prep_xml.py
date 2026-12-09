#!/usr/bin/env python3
"""Prepare an autounattend.xml for the DonkeyBox Windows VM ISO.

prep_xml.py IN.xml OUT.xml FRAGMENT.xml
  - refuses any XML that carries a product key (the key comes from firmware MSDM)
  - inserts the VM disk layout if the XML has none
  - fills @@DONKEYBOX_PASSWORD_B64@@ from env DONKEYBOX_WIN_PASSWORD (generator's obscured format)
  - hides setup's network and online-account pages (the local account is in the XML)
  - unless env DONKEYBOX_WIN_AUTO_ACTIVATE=yes: Windows never activates by itself (activate later in Settings)
"""
import base64, os, re, sys

src, dst, frag = sys.argv[1:4]
s = open(src, encoding="utf-8-sig").read()

KEY = re.compile(r"([A-Z0-9]{5}-){4}[A-Z0-9]{5}")
body = re.sub(r"<!--.*?-->", "", s, flags=re.S)  # the generator link may mention modes, not keys
if KEY.search(body) or KEY.search(s):
    sys.exit("REFUSED: this XML contains a product key. Use the generator's 'Firmware' edition mode.")

if "<DiskConfiguration>" not in s:
    f = open(frag, encoding="utf-8").read()
    inner = re.search(r"<fragment[^>]*>(.*)</fragment>", f, flags=re.S).group(1)
    m = re.search(r'(<settings pass="windowsPE">.*?<component name="Microsoft-Windows-Setup"[^>]*>)', s, flags=re.S)
    if not m:
        sys.exit("REFUSED: no windowsPE Microsoft-Windows-Setup component to put the disk layout in.")
    s = s[: m.end()] + inner + s[m.end():]
    print("inserted VM disk layout (disk 0 wipe)")

if "@@DONKEYBOX_PASSWORD_B64@@" in s:
    pw = os.environ.get("DONKEYBOX_WIN_PASSWORD")
    if not pw:
        sys.exit("REFUSED: XML needs a password and DONKEYBOX_WIN_PASSWORD is not set.")
    s = s.replace("@@DONKEYBOX_PASSWORD_B64@@", base64.b64encode((pw + "Password").encode("utf-16-le")).decode())

for tag in ("HideOnlineAccountScreens", "HideWirelessSetupInOOBE"):
    s = s.replace(f"<{tag}>false</{tag}>", f"<{tag}>true</{tag}>")

if os.environ.get("DONKEYBOX_WIN_AUTO_ACTIVATE", "no") != "yes" and "SkipAutoActivation" not in s:
    spp = ('<component name="Microsoft-Windows-Security-SPP-UX" processorArchitecture="amd64" '
           'publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">'
           '<SkipAutoActivation>true</SkipAutoActivation></component>')
    s, n = re.subn(r'(<settings pass="specialize">)', lambda m: m.group(1) + spp, s, count=1)
    if not n:
        s = s.replace("</unattend>", f'<settings pass="specialize">{spp}</settings></unattend>')
    print("auto-activation off (activate later: Settings > System > Activation)")

open(dst, "w", encoding="utf-8").write(s)
print("ok")
