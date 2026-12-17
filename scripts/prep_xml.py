#!/usr/bin/env python3
"""Prepare an autounattend.xml for the DonkeyBox Windows VM ISO.

prep_xml.py IN.xml OUT.xml FRAGMENT.xml
  - refuses any XML that carries a product key (the key comes from firmware MSDM)
  - inserts the VM disk layout if the XML has none
  - fills @@DONKEYBOX_PASSWORD_B64@@ from env DONKEYBOX_WIN_PASSWORD (generator's obscured format)
  - installs the VirtIO drivers from the ISO's $WinPEDriver$ folder into Windows (network card included)
  - hides setup's network and online-account pages (the local account is in the XML)
  - copies the ISO's donkeybox/ folder to C:\\ProgramData\\DonkeyBox and puts DonkeyBox-Logon.cmd in the All Users
    Startup folder (Donkey Kong from the Extras disc, Claude), each retried at logon until it has worked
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

def add_specialize(s, path):
    """Append a RunSynchronousCommand to the specialize pass (creating the pass/component if needed)."""
    m = re.search(r'<settings pass="specialize">.*?</settings>', s, flags=re.S)
    block = m.group(0) if m else None
    orders = [int(o) for o in re.findall(r"<Order>(\d+)</Order>", block or "")]
    cmd = (f'<RunSynchronousCommand wcm:action="add"><Order>{max(orders, default=0) + 1}</Order>'
           f'<Path>{path}</Path></RunSynchronousCommand>')
    if block and "</RunSynchronous>" in block:
        new = block.replace("</RunSynchronous>", cmd + "</RunSynchronous>", 1)
    else:
        comp = ('<component name="Microsoft-Windows-Deployment" processorArchitecture="amd64" '
                'publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">'
                f'<RunSynchronous>{cmd}</RunSynchronous></component>')
        new = (block.replace("</settings>", comp + "</settings>") if block
               else f'<settings pass="specialize">{comp}</settings>')
    return s.replace(block, new) if block else s.replace("</unattend>", new + "</unattend>")


# $WinPEDriver$ only feeds Windows PE; the installed Windows still needs NetKVM, or setup finds no network card.
DRV = (r'cmd.exe /c for %d in (C D E F G H I J) do if exist "%d:\$WinPEDriver$" '
       r'pnputil.exe /add-driver "%d:\$WinPEDriver$\*.inf" /subdirs /install')
if "$WinPEDriver$" not in s.split('<settings pass="specialize">')[-1]:
    s = add_specialize(s, DRV)
    print("VirtIO drivers (network) get installed into Windows")

# Logon helpers (Donkey Kong from the Extras disc, Claude): they need the signed-in user, so they start at logon.
LOGON = (r'cmd.exe /c for %d in (C D E F G H I J) do if exist "%d:\donkeybox\DonkeyBox-Logon.cmd" '
         r'(mkdir C:\ProgramData\DonkeyBox &amp; copy /y "%d:\donkeybox\*.*" C:\ProgramData\DonkeyBox\ '
         r'&amp; copy /y "%d:\donkeybox\DonkeyBox-Logon.cmd" "C:\ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp\")')
if "DonkeyBox-Logon.cmd" not in s:
    s = add_specialize(s, LOGON)
    print("Donkey Kong and Claude get installed at logon (each retries at the next logon until it works)")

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
