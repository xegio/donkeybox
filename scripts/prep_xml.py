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
    if len(path.replace("&amp;", "&")) > 259:  # Windows setup fails in specialize on a longer Path
        sys.exit(f"REFUSED: answer-file command over 259 characters: {path[:60]}...")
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

# After a crash Windows can ask "why did the computer shut down unexpectedly" and wait there forever (seen in run 19).
SDR = r'reg.exe add "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Reliability" /v ShutdownReasonOn /t REG_DWORD /d 0 /f'
if "ShutdownReasonOn" not in s:
    s = add_specialize(s, SDR)
    print("Shutdown reason prompt turned off")
# QEMU's clock runs in UTC (as Ubuntu keeps it), but Windows reads the clock as local time: the lock screen showed
# 7:08 at 00:08 Mountain time (practice VM, 2026-12-18). Tell Windows the clock is UTC.
RTU = r'reg.exe add "HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f'
if "RealTimeIsUniversal" not in s:
    s = add_specialize(s, RTU)
    print("Windows reads the VM's clock as UTC (right time from the first boot)")
# Logon helpers (Donkey Kong from the Extras disc, Claude): they need the signed-in user, so they start at logon.
# DonkeyBox-Setup.cmd on the install disc does the copying: the one-line version was 285 characters, over the
# 259 a specialize command may have, and Windows setup stopped with "The computer restarted unexpectedly".
LOGON = (r'cmd.exe /c for %d in (D E F G H I J) do if exist %d:\donkeybox\DonkeyBox-Setup.cmd '
         r'call %d:\donkeybox\DonkeyBox-Setup.cmd')
if "DonkeyBox-Setup.cmd" not in s:
    s = add_specialize(s, LOGON)
    print("Donkey Kong and Claude get installed at logon (each retries at the next logon until it works)")

for tag in ("HideOnlineAccountScreens", "HideWirelessSetupInOOBE", "HideLocalAccountScreen"):
    s = s.replace(f"<{tag}>false</{tag}>", f"<{tag}>true</{tag}>")
# The account is in the XML: setup must never show its own "who's going to use this PC" page.
if "<LocalAccount" in s and "<HideLocalAccountScreen>" not in s and "<OOBE>" in s:
    s = s.replace("<OOBE>", "<OOBE><HideLocalAccountScreen>true</HideLocalAccountScreen>", 1)
    print("local account page hidden (the account is in the XML)")

def add_firstlogon(s, cmdline, desc):
    """Append a FirstLogonCommands SynchronousCommand (oobeSystem, Microsoft-Windows-Shell-Setup)."""
    m = re.search(r'<settings pass="oobeSystem">.*?</settings>', s, flags=re.S)
    if not m:
        return s.replace("</unattend>", '<settings pass="oobeSystem"><component name="Microsoft-Windows-Shell-Setup" '
                         'processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" '
                         'versionScope="nonSxS"><FirstLogonCommands>' + _flc(1, cmdline, desc) +
                         '</FirstLogonCommands></component></settings></unattend>')
    block = m.group(0)
    orders = [int(o) for o in re.findall(r"<Order>(\d+)</Order>", re.search(r"<FirstLogonCommands>.*?</FirstLogonCommands>",
              block, flags=re.S).group(0))] if "<FirstLogonCommands>" in block else []
    cmd = _flc(max(orders, default=0) + 1, cmdline, desc)
    if "</FirstLogonCommands>" in block:
        new = block.replace("</FirstLogonCommands>", cmd + "</FirstLogonCommands>", 1)
    else:
        new = re.sub(r'(<component name="Microsoft-Windows-Shell-Setup"[^>]*>)',
                     lambda x: x.group(1) + "<FirstLogonCommands>" + cmd + "</FirstLogonCommands>", block, count=1)
    return s.replace(block, new)


def _flc(order, cmdline, desc):
    return (f'<SynchronousCommand wcm:action="add"><Order>{order}</Order><CommandLine>{cmdline}</CommandLine>'
            f'<Description>{desc}</Description></SynchronousCommand>')


# The install has a network, but setup must not fetch updates: no Dynamic Update in setup, and Windows Update
# held off by policy from specialize until the first logon (then the policy is removed again).
if "<DynamicUpdate>" not in s:
    s, n = re.subn(r'(<settings pass="windowsPE">.*?<component name="Microsoft-Windows-Setup"[^>]*>)',
                   lambda m: m.group(1) + "<DynamicUpdate><Enable>false</Enable><WillShowUI>Never</WillShowUI></DynamicUpdate>",
                   s, count=1, flags=re.S)
    if n:
        print("setup won't download updates")
WUP = r'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
if "DonkeyBox: Windows Update back on" not in s:
    s = add_specialize(s, rf'reg.exe add "{WUP}\AU" /v NoAutoUpdate /t REG_DWORD /d 1 /f')
    s = add_specialize(s, rf'reg.exe add "{WUP}" /v DoNotConnectToWindowsUpdateInternetLocations /t REG_DWORD /d 1 /f')
    s = add_firstlogon(s, rf'reg.exe delete "{WUP}" /f', "DonkeyBox: Windows Update back on")
    print("Windows Update off during setup, back on at the first logon")

# Power off after the first logon, so DonkeyBox sees the Windows install finish without anyone clicking Shut down
# (its own window covers the VM and takes the keyboard back, so clicking it is not easy either).
if os.environ.get("DONKEYBOX_WIN_SHUTDOWN", "no") == "yes" and "DonkeyBox: power off" not in s:
    s = add_firstlogon(s, r'shutdown.exe /s /t 30',
                       "DonkeyBox: power off")
    print("Windows powers off after the first logon")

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
