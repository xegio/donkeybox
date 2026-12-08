#!/usr/bin/env python3
"""Prepare an autounattend.xml for the Genesis Windows VM ISO.

prep_xml.py IN.xml OUT.xml FRAGMENT.xml
  - refuses any XML that carries a product key (the key comes from firmware MSDM)
  - inserts the VM disk layout if the XML has none
  - fills @@GENESIS_PASSWORD_B64@@ from env GENESIS_WIN_PASSWORD (generator's obscured format)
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

if "@@GENESIS_PASSWORD_B64@@" in s:
    pw = os.environ.get("GENESIS_WIN_PASSWORD")
    if not pw:
        sys.exit("REFUSED: XML needs a password and GENESIS_WIN_PASSWORD is not set.")
    s = s.replace("@@GENESIS_PASSWORD_B64@@", base64.b64encode((pw + "Password").encode("utf-16-le")).decode())

open(dst, "w", encoding="utf-8").write(s)
print("ok")
