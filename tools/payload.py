#!/usr/bin/env python3
"""DonkeyBox payload builder: everything the install needs, on the stick's big exFAT partition (DBXPAYLOAD),
so the laptop install runs with no network at all.

  payload.py build   ROOT [--from DIR ...] [--no-fetch] [--ai] [--macinst ROOT2]   fill ROOT; reuse local copies first
  payload.py refresh ROOT [--from DIR ...] [--ai]                fetch only what changed or is missing
  payload.py verify  ROOT                                         sha256 of every file against SHA256SUMS
  payload.py status  ROOT [--from DIR ...]                        what is there, what is missing (no network)

Layout of ROOT (the DBXPAYLOAD partition):
  ubuntu/   ubuntu-24.04.x-desktop-amd64.iso     (the live partition is rebuilt from this: no redownload)
  windows/  the Windows 11 x64 ISO (any name; found by size and volume label) [+ autounattend.xml]
  virtio/   virtio-win.iso
  macos/    InstallAssistant-<ver>-<build>.pkg (FULL installer)  OSX-KVM.tar.gz
  mame/     Windows MAME (Stage 0 plays Donkey Kong offline); Linux MAME is in apt/
  claude/   nothing now: Ubuntu gets Claude from apt/, the VMs from claude.ai at first logon (older sticks: unused)
  apt/      flat apt repo (pool/*.deb, Packages, Packages.gz) + upstream/ (signed InRelease + indexes) + keys/
  roms/     dkong.zip
  ai/       optional: ollama-linux-amd64.tar.zst, ollama-models/, open-webui.tar
  private/  msdm.bin copy (NOT in SHA256SUMS, never touched by refresh)
  SHA256SUMS   payload.json

--macinst ROOT2 (the stick's DBXMACINST partition): the macOS FULL installer goes there instead of macos/, next to
install.sh, with its own SHA256SUMS. The Mac VM reads that partition straight from the stick (read-only), so the
install never copies the 17 GB installer. An installer already in ROOT/macos/ is moved there.

Output: one line per event; progress lines look like  "PROGRESS <pct> <done> <total> <label>"  so the PowerShell
and bash wrappers can draw their own bars. Exit 0 = OK; 2 = something required is missing (listed as MISSING lines).
Stdlib only (runs on factory Windows through an embedded Python, or on any Linux).
"""
import argparse, bz2, gzip, hashlib, io, json, lzma, os, re, shutil, sys, tarfile, time, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor

UA = "DonkeyBox-payload/1"
UBUNTU = "https://releases.ubuntu.com/24.04"
ARCHIVE = "http://archive.ubuntu.com/ubuntu"
SECURITY = "http://security.ubuntu.com/ubuntu"
# virtio-win pinned to one release (review M6: "stable-virtio" moves, so a hash could not be checked). Newer release:
# change all three here and in scripts/donkeybox.sh (the test checks that they agree).
VIRTIO_URL = ("https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-virtio/"
              "virtio-win-0.1.302-1/virtio-win-0.1.302.iso")
VIRTIO_SHA256 = "303f7ae40dad495d6ae474fdc571df58958a4dbc5c37a522d80f9a203867949d"
VIRTIO_SIZE = 877373440
# OSX-KVM pinned to one commit (review M6: its fetch script runs as Administrator, so not a moving branch). This is the
# "Support for macOS Tahoe" commit (2026-01-26) that every practice run used. Same pin in scripts/donkeybox.sh.
OSXKVM_COMMIT = "4c378a4b5e0b219783683012bec680325eb40719"
OSXKVM_TAR = f"https://github.com/kholia/OSX-KVM/archive/{OSXKVM_COMMIT}.tar.gz"
CLAUDE_DESKTOP = {}   # no desktop app downloads here: Ubuntu gets it from Anthropic's apt repo (APT_SOURCES); the Windows and macOS VMs install Claude themselves from claude.ai at first logon (Extras disc installers)
# Ollama ships Linux builds as .tar.zst only (the .tgz asset is gone since late 2025: 404).
OLLAMA_TAR = "https://ollama.com/download/ollama-linux-amd64.tar.zst"
OLLAMA_REG = "https://registry.ollama.ai"
# macOS: the FULL installer (InstallAssistant.pkg) from Apple's software update catalog, newest of this major
# version unless DONKEYBOX_MACOS_BUILD names one; the recovery image comes from OSX-KVM's fetch-macOS-v2.py.
APPLE_CATALOG = ("https://swscan.apple.com/content/catalogs/others/index-26-15-14-13-12-10.16-10.15-10.14-10.13-10.12-"
                 "10.11-10.10-10.9-mountainlion-lion-snowleopard-leopard.merged-1.sucatalog")
APPLE_UA = {"User-Agent": "Software%20Update (unknown version) CFNetwork/1.0 Darwin/25.0.0"}
MACOS_MAJOR = os.environ.get("DONKEYBOX_MACOS_MAJOR", "26")          # 26 = Tahoe
MACOS_BUILD = os.environ.get("DONKEYBOX_MACOS_BUILD", "")
MACOS_SHORT = os.environ.get("DONKEYBOX_MACOS_SHORTNAME", "tahoe")   # for the recovery image

# apt sources: (id, base url, suite, components, keyring kind for the live-session check)
APT_SOURCES = [
    ("noble", ARCHIVE, "noble", ["main", "restricted", "universe", "multiverse"], "ubuntu"),
    ("noble-updates", ARCHIVE, "noble-updates", ["main", "restricted", "universe", "multiverse"], "ubuntu"),
    ("noble-security", SECURITY, "noble-security", ["main", "restricted", "universe", "multiverse"], "ubuntu"),
    ("claude-code", "https://downloads.claude.ai/claude-code/apt/stable", "stable", ["main"], "claude"),
    ("claude-desktop", "https://downloads.claude.ai/claude-desktop/apt/stable", "stable", ["main"], "claude"),
]
CLAUDE_KEYS = {"claude-code.asc": "https://downloads.claude.ai/keys/claude-code.asc",
               "claude-desktop.asc": "https://downloads.claude.ai/claude-desktop/key.asc"}

# What DonkeyBox installs, by stage (kept in step with scripts/donkeybox.sh).
PKG_LIVE = ("wimtools xorriso curl git python3 mame qemu-utils parted openssh-server python3-gi gir1.2-gtk-3.0 "
            "gir1.2-vte-2.91 gir1.2-webkit2-4.1 gir1.2-keybinder-3.0 xdotool 7zip exfatprogs gnupg dmg2img").split()
PKG_HOST = ("mame qemu-system-x86 qemu-system-gui qemu-utils ovmf swtpm swtpm-tools cryptsetup lvm2 exfatprogs dmidecode "
            "git curl python3 openssh-server busybox-static mmdebstrap refind grub-efi-amd64-bin tpm2-tools jq 7zip "
            "dmg2img wimtools xorriso rsync "
            # Secure Boot signing (Gamma, Dec 31: the install is offline, binutils is on neither the ISO nor the stick,
            # apt stopped the whole run): sbsign, mokutil, objcopy (rEFInd's SBAT section)
            "sbsigntool mokutil binutils").split()
PKG_CLAUDE = "claude-code claude-desktop virtiofsd".split()
PKG_AI = "mesa-vulkan-drivers vulkan-tools docker.io zstd".split()
PKG_LAUNCHER = ("linux-image-generic-hwe-24.04 linux-firmware initramfs-tools systemd-sysv systemd-resolved udev kmod "
                "cryptsetup lvm2 qemu-system-x86 qemu-system-gui ovmf swtpm swtpm-tools cage dbus libpam-systemd "
                "tpm2-tools fonts-dejavu-core iwd wireless-regdb apt python3 pciutils usbutils").split()
AI_MODELS = os.environ.get("DONKEYBOX_PAYLOAD_MODELS", "llama3.2:3b").split()

STOP = False


def say(*a):
    print(*a, flush=True)


def progress(label, done, total):
    pct = int(100 * done / total) if total else 0
    say(f"PROGRESS {pct} {done} {total} {label}")


def human(n):
    for u in ("B", "KiB", "MiB", "GiB", "TiB"):
        if n < 1024 or u == "TiB":
            return f"{n:.2f} {u}" if u != "B" else f"{n} B"
        n /= 1024


# ---------------------------------------------------------------- http
def http(url, data=None, headers=None, timeout=60):
    h = {"User-Agent": UA}
    h.update(headers or {})
    return urllib.request.urlopen(urllib.request.Request(url, data=data, headers=h), timeout=timeout)


def get_bytes(url, headers=None):
    with http(url, headers=headers) as r:
        return r.read()


def fetch(url, dest, label=None, size=None, sha256=None, headers=None, quiet=False):
    """Resumable download to dest (via dest.part). Checks size and sha256 when given. Returns sha256 hex."""
    label = label or os.path.basename(dest)
    os.makedirs(os.path.dirname(dest) or ".", exist_ok=True)
    part = dest + ".part"
    for attempt in range(1, 9):
        have = os.path.getsize(part) if os.path.exists(part) else 0
        if size and have > size:
            os.remove(part); have = 0
        h = dict(headers or {})
        if have:
            h["Range"] = f"bytes={have}-"
        try:
            with http(url, headers=h, timeout=120) as r:
                if have and r.status != 206:
                    have = 0
                cl = int(r.headers.get("Content-Length") or 0)
                total = size or (have + cl)
                expect = size or (have + cl if cl else 0)   # urllib's read(n) just stops if the server hangs up early
                last = 0
                with open(part, "ab" if have else "wb") as f:
                    while True:
                        b = r.read(1 << 20)
                        if not b:
                            break
                        f.write(b); have += len(b)
                        if not quiet and time.time() - last > 1:
                            progress(label, have, total); last = time.time()
            if expect and have != expect:
                raise IOError(f"short read {have}/{expect}")
            break
        except Exception as e:  # noqa: BLE001 - retry anything network-ish
            if attempt == 8:
                raise
            say(f"WARN {label}: {e} (retry {attempt})")
            time.sleep(min(60, 5 * attempt))
    digest = sha256_file(part, label if not quiet else None)
    if sha256 and digest != sha256.lower():
        os.remove(part)
        raise IOError(f"{label}: SHA256 MISMATCH (deleted, rerun)")
    os.replace(part, dest)
    return digest


def sha256_file(path, label=None):
    h = hashlib.sha256(); total = os.path.getsize(path); done = 0; last = 0
    with open(path, "rb") as f:
        while True:
            b = f.read(8 << 20)
            if not b:
                break
            h.update(b); done += len(b)
            if label and time.time() - last > 1:
                progress(f"SHA256 {label}", done, total); last = time.time()
    return h.hexdigest()


# ---------------------------------------------------------------- state: SHA256SUMS + payload.json
class Payload:
    def __init__(self, root):
        self.root = os.path.abspath(root)
        self.meta_path = os.path.join(self.root, "payload.json")
        self.meta = {"version": 1, "items": {}, "hashes": {}}
        if os.path.exists(self.meta_path):
            with open(self.meta_path, encoding="utf-8") as f:
                self.meta = json.load(f)
        self.meta.setdefault("hashes", {})
        self.meta.setdefault("items", {})
        self.missing = []

    def p(self, rel):
        return os.path.join(self.root, *rel.split("/"))

    def have(self, rel):
        return os.path.isfile(self.p(rel))

    def record(self, rel, sha, source, note=""):
        st = os.stat(self.p(rel))
        self.meta["hashes"][rel] = {"sha256": sha, "size": st.st_size, "mtime": int(st.st_mtime)}
        self.meta["items"][rel] = {"source": source, "note": note, "added": time.strftime("%Y-%m-%d %H:%M:%S")}

    def known_hash(self, rel):
        """Cached hash if size+mtime unchanged (rehashing 40 GB on every refresh would take ages)."""
        e = self.meta["hashes"].get(rel)
        if not e or not self.have(rel):
            return None
        st = os.stat(self.p(rel))
        return e["sha256"] if (e["size"] == st.st_size and e["mtime"] == int(st.st_mtime)) else None

    def ensure_hash(self, rel, source="local"):
        sha = self.known_hash(rel)
        if not sha:
            sha = sha256_file(self.p(rel), rel)
            self.record(rel, sha, self.meta["items"].get(rel, {}).get("source", source))
        return sha

    def drop(self, rel):
        self.meta["hashes"].pop(rel, None); self.meta["items"].pop(rel, None)

    def write(self):
        # every file except private/ and the two index files; hashes come from the cache or are computed now
        rels = []
        for d, _, files in os.walk(self.root):
            for fn in files:
                rel = os.path.relpath(os.path.join(d, fn), self.root).replace(os.sep, "/")
                if rel.startswith(("private/", "System Volume Information/")) or rel in ("SHA256SUMS", "payload.json") \
                        or rel.endswith(".part"):
                    continue
                rels.append(rel)
        for rel in list(self.meta["hashes"]):
            if rel not in rels:
                self.drop(rel)
        lines = [f"{self.ensure_hash(rel)}  {rel}" for rel in sorted(rels)]
        with open(self.p("SHA256SUMS.tmp"), "w", encoding="ascii", newline="\n") as f:
            f.write("\n".join(lines) + "\n")
        os.replace(self.p("SHA256SUMS.tmp"), self.p("SHA256SUMS"))
        self.meta["written"] = time.strftime("%Y-%m-%d %H:%M:%S")
        with open(self.meta_path + ".tmp", "w", encoding="utf-8") as f:
            json.dump(self.meta, f, indent=1, sort_keys=True)
        os.replace(self.meta_path + ".tmp", self.meta_path)
        say(f"OK SHA256SUMS: {len(lines)} files")


PAYLOAD_PL = None   # the main payload (set in main); --macinst items report MISSING through it


# ---------------------------------------------------------------- local copies
def find_local(dirs, pattern, min_size=0):
    rx = re.compile(pattern, re.I)
    hits = []
    for base in dirs:
        if not os.path.isdir(base):
            continue
        for d, sub, files in os.walk(base):
            depth = os.path.relpath(d, base).count(os.sep)
            if depth >= 3:
                sub[:] = []
            sub[:] = [s for s in sub if s.lower() not in ("vector", "qdrant_storage", "venv", ".git", "node_modules")]
            for fn in files:
                fp = os.path.join(d, fn)
                if rx.fullmatch(fn) and os.path.getsize(fp) >= min_size:
                    hits.append(fp)
    return sorted(hits, key=lambda p: os.path.getmtime(p), reverse=True)


PRODUCT_KEY = re.compile(r"([A-Z0-9]{5}-){4}[A-Z0-9]{5}")   # as scripts/prep_xml.py, which refuses such an XML


def xml_has_key(path):
    try:
        return bool(PRODUCT_KEY.search(open(path, encoding="utf-8-sig", errors="replace").read()))
    except OSError:
        return False


def place(pl, src, rel, sha_expected=None, source="local"):
    """Copy a verified local file into the payload (skips if the payload already holds the same bytes)."""
    if pl.have(rel) and os.path.getsize(pl.p(rel)) == os.path.getsize(src):
        sha = pl.ensure_hash(rel)
        if not sha_expected or sha == sha_expected.lower():
            say(f"OK {rel} already in the payload")
            return sha
    side = src + ".sha256"   # a hash you already recorded next to the file ("<hex>  name"): trusted, not re-hashed
    if not sha_expected and os.path.isfile(side):
        with open(side, encoding="utf-8-sig") as f: sha = f.read().split()[0].lower()
        say(f"INFO {os.path.basename(src)}: using the recorded SHA256 ({os.path.basename(side)})")
    else:
        sha = sha256_file(src, os.path.basename(src))
    if sha_expected and sha != sha_expected.lower():
        say(f"WARN {src}: SHA256 MISMATCH with the published hash - not used")
        return None
    os.makedirs(os.path.dirname(pl.p(rel)), exist_ok=True)
    total = os.path.getsize(src); done = 0; last = 0
    with open(src, "rb") as i, open(pl.p(rel) + ".part", "wb") as o:
        while True:
            b = i.read(8 << 20)
            if not b:
                break
            o.write(b); done += len(b)
            if time.time() - last > 1:
                progress(f"copy {rel}", done, total); last = time.time()
    os.replace(pl.p(rel) + ".part", pl.p(rel))
    pl.record(rel, sha, source)
    say(f"OK {rel} from {src} ({human(total)})")
    return sha


# ---------------------------------------------------------------- items
def item_ubuntu(pl, a):
    sums = None
    if not a.no_fetch:
        try:
            sums = get_bytes(f"{UBUNTU}/SHA256SUMS").decode()
        except Exception as e:  # noqa: BLE001
            say(f"WARN Canonical SHA256SUMS not reachable: {e}")
    want = None
    if sums:
        m = [l for l in sums.splitlines() if re.search(r"ubuntu-24\.04[.\d]*-desktop-amd64\.iso", l)]
        if m:
            sha, name = m[-1].split()[0], m[-1].split()[-1].lstrip("*")
            want = (name, sha)
    for f in find_local(a.dirs, r"ubuntu-24\.04[.\d]*-desktop-amd64\.iso", 1 << 30):
        name = os.path.basename(f)
        if want and name != want[0]:
            say(f"INFO {name} is not the newest point release ({want[0]}): kept only if nothing newer")
        if not want or name == want[0]:
            if place(pl, f, f"ubuntu/{name}", want[1] if want else None, "local (Canonical SHA256SUMS)" if want else "local"):
                prune(pl, "ubuntu", name); return
    if want and not a.no_fetch:
        rel = f"ubuntu/{want[0]}"
        if pl.have(rel) and pl.ensure_hash(rel) == want[1]:
            say(f"OK {rel} up to date"); return
        sha = fetch(f"{UBUNTU}/{want[0]}", pl.p(rel), sha256=want[1])
        pl.record(rel, sha, f"{UBUNTU}/{want[0]}"); prune(pl, "ubuntu", want[0]); return
    d = pl.p("ubuntu")   # a new payload has no ubuntu/ yet: that is "missing", not a crash
    if not (os.path.isdir(d) and any(n.endswith(".iso") for n in os.listdir(d))):
        pl.missing.append(("Ubuntu 24.04 desktop ISO", UBUNTU, "~6.3 GB"))


def prune(pl, folder, keep):
    d = pl.p(folder)
    for fn in os.listdir(d):
        if fn != keep and fn.endswith(".iso"):
            os.remove(os.path.join(d, fn)); pl.drop(f"{folder}/{fn}"); say(f"OK removed older {folder}/{fn}")


def is_windows_iso(path):
    """A Windows x64 install image: ISO 9660 volume label like CCCOMA_X64FRE_EN-US_DV9 (or a Windows-looking name)."""
    try:
        with open(path, "rb") as f:
            f.seek(0x8028); label = f.read(32).decode("ascii", "replace").strip()
    except OSError:
        return False
    if re.search(r"X64FRE", label, re.I):
        return True
    return not label and re.search(r"win", os.path.basename(path), re.I) is not None


def item_windows(pl, a):
    # Your answer file (no key, no password: activation comes from the firmware MSDM table). Newest wins.
    # A practice run's answer file (autounattend.e2e.xml, made for the hands-off VM runs) wins only in a practice
    # build (--practice: Stage 0 -TargetImage). A real stick never takes it, even when one lies around on this PC.
    xmls = find_local(a.dirs, r"autounattend(\.e2e)?\.xml")
    if getattr(a, "practice", False):
        xmls = [x for x in xmls if x.lower().endswith(".e2e.xml")] or xmls
    else:
        xmls = [x for x in xmls if not x.lower().endswith(".e2e.xml")]
    # The live session refuses an answer file with a product key (scripts/prep_xml.py, same pattern): skip those here,
    # or the install stops at "Unattended Windows ISO" after the stick has been built and booted.
    keyed = [x for x in xmls if xml_has_key(x)]
    for x in keyed:
        say(f"SKIP {x}: this answer file contains a product key (DonkeyBox refuses it: make one with the generator's 'Firmware' edition)")
    xmls = [x for x in xmls if x not in keyed]
    if xmls:
        place(pl, xmls[0], "windows/autounattend.xml", None, "local (your answer file)")
    # Microsoft's links expire: the ISO always comes from a local copy (the download page, guided by Stage 0).
    if any(fn.lower().endswith(".iso") for fn in (os.listdir(pl.p("windows")) if os.path.isdir(pl.p("windows")) else [])):
        for fn in os.listdir(pl.p("windows")):
            if fn.lower().endswith(".iso"):
                pl.ensure_hash(f"windows/{fn}"); say(f"OK windows/{fn} in the payload")
        return
    # Any finished .iso over 4 GB that is a Windows x64 image, whatever Microsoft names it this month
    # (Win11_25H2_English_x64_v2.iso, Windows11_Client_x64_en-us_26300_9457.iso, ...): judged by its volume label.
    hits = [h for h in find_local(a.dirs, r".*\.iso", 4 << 30) if is_windows_iso(h)]
    if hits:
        place(pl, hits[0], f"windows/{os.path.basename(hits[0])}", None, "local (compare with Microsoft's published hash)")
    else:
        pl.missing.append(("Windows 11 ISO (x64, English)", "https://www.microsoft.com/software-download/windows11", "~7.9 GB"))


def item_virtio(pl, a):
    rel = "virtio/virtio-win.iso"
    if pl.have(rel) and pl.ensure_hash(rel) == VIRTIO_SHA256:
        say(f"OK {rel} up to date"); return
    for hit in find_local(a.dirs, r"virtio-win.*\.iso", 100 << 20):   # another release doesn't match the pin: skipped
        if place(pl, hit, rel, VIRTIO_SHA256):
            return
    if a.no_fetch:
        pl.missing.append(("virtio-win.iso", VIRTIO_URL, "~0.9 GB")); return
    pl.record(rel, fetch(VIRTIO_URL, pl.p(rel), size=VIRTIO_SIZE, sha256=VIRTIO_SHA256), VIRTIO_URL)


def item_macos(pl, a):
    full_installer(a.mi or pl, "" if a.mi else "macos/", a)
    _macos_rest(pl, a)


def full_installer(dst, pre, a):
    """The FULL installer into dst under prefix pre (DBXMACINST root, or the payload's macos/)."""
    d = dst.p(pre.rstrip("/")) if pre else dst.root
    rx = r"InstallAssistant.*\.pkg"
    have = [fn for fn in (os.listdir(d) if os.path.isdir(d) else []) if re.fullmatch(rx, fn)]
    old = PAYLOAD_PL.p("macos") if dst is not PAYLOAD_PL else None
    if not have and old and os.path.isdir(old):   # an older stick kept it in the payload: move it over
        for fn in [f for f in os.listdir(old) if re.fullmatch(rx, f)]:
            src = os.path.join(old, fn)
            if place(dst, src, pre + fn, PAYLOAD_PL.known_hash(f"macos/{fn}"), "moved from the payload"):
                if os.path.exists(src + ".integrityDataV1"):
                    place(dst, src + ".integrityDataV1", pre + fn + ".integrityDataV1")
                    os.remove(src + ".integrityDataV1")
                os.remove(src); have = [fn]; break
    if not have:
        for f in find_local(a.dirs, rx, 8 << 30):
            side = f + ".sha256"   # written by fetch-macos-tahoe.ps1 after the catalog size check
            want = open(side).read().split()[0] if os.path.exists(side) else None
            if place(dst, f, pre + os.path.basename(f), want, "local (Apple catalog, size-checked)"):
                if os.path.exists(f + ".integrityDataV1"):
                    place(dst, f + ".integrityDataV1", pre + os.path.basename(f) + ".integrityDataV1")
                have = [os.path.basename(f)]; break
    if not have and not a.no_fetch:
        have = macos_full_installer(dst, pre)
    if not have:
        PAYLOAD_PL.missing.append(("macOS FULL installer (InstallAssistant.pkg)", "Apple software catalog", "~17 GB"))


def _macos_rest(pl, a):
    rel = "macos/OSX-KVM.tar.gz"
    if not pl.have(rel):
        hits = find_local(a.dirs, r"OSX-KVM.*\.tar\.gz", 1 << 20)
        if hits:
            place(pl, hits[0], rel)
        elif a.no_fetch:
            pl.missing.append(("OSX-KVM (OpenCore image, OVMF)", OSXKVM_TAR, "~0.1 GB"))
        else:
            pl.record(rel, fetch(OSXKVM_TAR, pl.p(rel)), OSXKVM_TAR)
    # The recovery image (BaseSystem.dmg) the macOS VM boots first.
    if not pl.have("macos/BaseSystem.dmg"):
        hits = find_local(a.dirs, r"BaseSystem\.dmg", 100 << 20)
        if hits:
            place(pl, hits[0], "macos/BaseSystem.dmg")
            ck = hits[0][:-4] + ".chunklist"
            if os.path.isfile(ck):
                place(pl, ck, "macos/BaseSystem.chunklist")
        elif a.no_fetch or not pl.have(rel):
            pl.missing.append(("macOS recovery image (BaseSystem.dmg)", "Apple (OSX-KVM fetch-macOS-v2.py)", "~0.9 GB"))
        else:
            macos_recovery(pl, rel)


def macos_full_installer(pl, pre="macos/"):
    """Newest InstallAssistant.pkg of MACOS_MAJOR (or MACOS_BUILD) from Apple's catalog: resumable, size-checked."""
    import plistlib
    say("INFO macOS full installer: reading Apple's software catalog")
    try:
        cat = plistlib.loads(get_bytes(APPLE_CATALOG, APPLE_UA))
    except Exception as e:  # noqa: BLE001
        say(f"WARN Apple's catalog not reachable: {e}"); return []
    cands = []
    for pid, p in cat.get("Products", {}).items():
        if "InstallAssistantPackageIdentifiers" not in p.get("ExtendedMetaInfo", {}):
            continue
        ia = next((k for k in p.get("Packages", []) if k.get("URL", "").endswith("/InstallAssistant.pkg")), None)
        dist = p.get("Distributions", {}).get("English") or p.get("Distributions", {}).get("en")
        if ia and dist:
            cands.append((p.get("PostDate"), pid, ia, dist))
    pick = None
    for posted, pid, ia, dist in sorted(cands, key=lambda c: c[0], reverse=True):
        try:
            d = get_bytes(dist, APPLE_UA).decode("utf-8", "replace")
        except Exception:  # noqa: BLE001
            continue
        b = re.search(r"<key>BUILD</key>\s*<string>([^<]+)</string>", d)
        v = re.search(r"<key>VERSION</key>\s*<string>([^<]+)</string>", d)
        if not (b and v):
            continue
        b, v = b.group(1), v.group(1)
        if (MACOS_BUILD and b == MACOS_BUILD) or (not MACOS_BUILD and v.split(".")[0] == MACOS_MAJOR):
            pick = (v, b, ia); break
    if not pick:
        say(f"WARN no macOS {MACOS_BUILD or MACOS_MAJOR} full installer in Apple's catalog"); return []
    v, b, ia = pick
    name = f"InstallAssistant-{v}-{b}.pkg"; rel = f"{pre}{name}"
    say(f"INFO macOS {v} ({b}): {human(ia['Size'])} from Apple")
    sha = fetch(ia["URL"], pl.p(rel), label=f"macOS {v} full installer", size=int(ia["Size"]), headers=APPLE_UA)
    pl.record(rel, sha, ia["URL"], "Apple catalog, size-checked")
    if ia.get("IntegrityDataURL"):
        irel = rel + ".integrityDataV1"
        pl.record(irel, fetch(ia["IntegrityDataURL"], pl.p(irel), headers=APPLE_UA, quiet=True), ia["IntegrityDataURL"])
    say(f"OK {rel} (size MATCH with Apple's catalog)")
    return [name]


def macos_recovery(pl, osxkvm_rel):
    """BaseSystem.dmg through OSX-KVM's own fetch-macOS-v2.py (stdlib only), run with this same Python."""
    import subprocess, tempfile
    with tempfile.TemporaryDirectory() as t:
        with tarfile.open(pl.p(osxkvm_rel)) as tf:
            m = next(x for x in tf.getmembers() if x.name.endswith("/fetch-macOS-v2.py"))
            src = os.path.dirname(m.name)
            for x in tf.getmembers():   # the script plus its boards.json
                if os.path.dirname(x.name) == src and x.isfile() and x.name.rsplit("/", 1)[-1] in ("fetch-macOS-v2.py", "boards.json"):
                    x.name = os.path.basename(x.name); tf.extract(x, t)
        say(f"INFO macOS recovery image ({MACOS_SHORT}) from Apple")
        # Its progress bars ask for the terminal width, which fails on a pipe (Windows: "handle is invalid"): fixed width.
        run = ("import os, runpy, sys; os.get_terminal_size = lambda *a: os.terminal_size((100, 24)); "
               f"sys.argv = ['fetch-macOS-v2.py', '-s', {MACOS_SHORT!r}, '-o', 'out', '-n', 'BaseSystem']; "
               "sys.path.insert(0, '.'); runpy.run_path('fetch-macOS-v2.py', run_name='__main__')")
        r = subprocess.run([sys.executable, "-I", "-c", run], cwd=t, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        # With -s it ignores -o/-n and saves under the URL's own name in the current folder: take any .dmg it left.
        dmgs = [os.path.join(d, f) for d, _, fs in os.walk(t) for f in fs if f.lower().endswith(".dmg")]
        dmg = max(dmgs, key=os.path.getsize) if dmgs else ""
        if r.returncode or not dmg:
            say(f"WARN macOS recovery image download failed: {r.stdout.strip()[-300:]}")
            pl.missing.append(("macOS recovery image (BaseSystem.dmg)", "Apple (OSX-KVM fetch-macOS-v2.py)", "~0.9 GB"))
            return
        place(pl, dmg, "macos/BaseSystem.dmg", source="Apple recovery (fetch-macOS-v2.py)")
        ck = dmg[:-4] + ".chunklist"
        if os.path.isfile(ck):
            place(pl, ck, "macos/BaseSystem.chunklist", source="Apple recovery (fetch-macOS-v2.py)")


def item_mame_rom(pl, a):
    hits = find_local(a.dirs, r"mame\d+b?_x64\.exe", 10 << 20)
    if hits:
        place(pl, hits[0], f"mame/{os.path.basename(hits[0])}")
    roms = [a.rom] if a.rom and os.path.isfile(a.rom) else find_local(a.dirs, r"dkong\.zip")   # the ROM Stage 0 checked with MAME first
    if roms:
        place(pl, roms[0], "roms/dkong.zip")
    elif not pl.have("roms/dkong.zip"):
        pl.missing.append(("dkong.zip (your own ROM dump)", "you", "22 KB"))


def item_claude(pl, a):
    # No Claude Code binary any more (review L5): Ubuntu installs Claude from the payload's apt repo (APT_SOURCES), and
    # the VMs from claude.ai at first logon, so a ~200 MB copy here was dead weight. Older sticks keep theirs, unused.
    for rel, url in CLAUDE_DESKTOP.items():
        rel = "claude/" + rel
        try:
            with http(url) as r:
                size = int(r.headers.get("Content-Length") or 0); final = r.geturl()
            if pl.have(rel) and os.path.getsize(pl.p(rel)) == size and pl.meta["items"].get(rel, {}).get("note") == final:
                say(f"OK {rel} up to date"); continue
            pl.record(rel, fetch(final, pl.p(rel), size=size or None), url, note=final)
        except Exception as e:  # noqa: BLE001
            say(f"WARN {rel}: {e}")
            if not pl.have(rel):
                pl.missing.append((f"Claude desktop ({rel})", url, "~0.2 GB"))


def item_ai(pl, a):
    if not a.ai:
        return
    if a.no_fetch:
        if not pl.have("ai/ollama-linux-amd64.tar.zst"):
            pl.missing.append(("Ollama + models + Open WebUI (optional AI stack)", "ollama.com / ghcr.io", "~8 GB"))
        return
    rel = "ai/ollama-linux-amd64.tar.zst"
    size = int(http(OLLAMA_TAR).headers.get("Content-Length") or 0)
    if not (pl.have(rel) and os.path.getsize(pl.p(rel)) == size):
        pl.record(rel, fetch(OLLAMA_TAR, pl.p(rel), size=size or None), OLLAMA_TAR)
    for model in AI_MODELS:  # ollama's own layout: manifests/... + blobs/sha256-...
        name, tag = (model.split(":") + ["latest"])[:2]
        mrel = f"ai/ollama-models/manifests/registry.ollama.ai/library/{name}/{tag}"
        man = get_bytes(f"{OLLAMA_REG}/v2/library/{name}/manifests/{tag}",
                        headers={"Accept": "application/vnd.docker.distribution.manifest.v2+json"})
        for layer in json.loads(man)["layers"] + [json.loads(man)["config"]]:
            dg = layer["digest"].split(":")[1]
            brel = f"ai/ollama-models/blobs/sha256-{dg}"
            if pl.have(brel) and pl.ensure_hash(brel) == dg:
                continue
            pl.record(brel, fetch(f"{OLLAMA_REG}/v2/library/{name}/blobs/sha256:{dg}", pl.p(brel), sha256=dg,
                                  label=f"{model} {dg[:12]}"), f"ollama {model}")
        os.makedirs(os.path.dirname(pl.p(mrel)), exist_ok=True)
        with open(pl.p(mrel), "wb") as f:
            f.write(man)
        say(f"OK model {model}")
    say("INFO Open WebUI image: pulled by docker on first online boot (docker save tar not built here)")


# ---------------------------------------------------------------- apt: indexes, resolver, flat repo
def vercmp(a, b):
    """Debian version comparison (dpkg's algorithm)."""
    def split(v):
        e, _, rest = v.partition(":") if ":" in v else ("0", "", v)   # the epoch ends at the FIRST colon (upstream may hold more)
        u, _, r = rest.rpartition("-") if "-" in rest else (rest, "", "0")
        return int(e or 0), u, r

    def order(c):
        if c == "~": return -1
        if c.isdigit(): return 0
        if c.isalpha(): return ord(c)
        return ord(c) + 256

    def cmp(x, y):
        while x or y:
            nx = re.match(r"\D*", x).group(); ny = re.match(r"\D*", y).group()
            for i in range(max(len(nx), len(ny))):
                cx = order(nx[i]) if i < len(nx) else 0; cy = order(ny[i]) if i < len(ny) else 0
                if cx != cy: return -1 if cx < cy else 1
            x = x[len(nx):]; y = y[len(ny):]
            dx = re.match(r"\d*", x).group(); dy = re.match(r"\d*", y).group()
            ix = int(dx or 0); iy = int(dy or 0)
            if ix != iy: return -1 if ix < iy else 1
            x = x[len(dx):]; y = y[len(dy):]
        return 0
    ea, ua, ra = split(a); eb, ub, rb = split(b)
    if ea != eb: return -1 if ea < eb else 1
    return cmp(ua, ub) or cmp(ra, rb)


def parse_stanzas(text):
    for block in re.split(r"\n\s*\n", text):
        if block.strip():
            d = {}; key = None
            for line in block.splitlines():
                if line[:1] in (" ", "\t") and key:
                    d[key] += "\n" + line
                elif ":" in line:
                    key, _, v = line.partition(":"); d[key] = v.strip()
            d["_raw"] = block.strip("\n")
            yield d


def load_sources(pl, a):
    """Fetch InRelease + binary-amd64 Packages per source into apt/upstream/<id>/; returns list of stanzas."""
    all_st = []
    for sid, base, suite, comps, kind in APT_SOURCES:
        up = f"apt/upstream/{sid}"
        os.makedirs(pl.p(up), exist_ok=True)
        if not a.no_fetch:
            # Both signed forms when the repo has them: payload-verify.py accepts whichever one verifies. Run 23
            # (2026-12-18): claude-desktop's new InRelease had a BAD signature while its Release.gpg was good.
            files = {}
            for n in ("InRelease", "Release", "Release.gpg"):
                try:
                    files[n] = get_bytes(f"{base}/dists/{suite}/{n}")
                except urllib.error.HTTPError as e:
                    if e.code != 404:
                        raise
            if "InRelease" not in files and not ("Release" in files and "Release.gpg" in files):
                raise IOError(f"{sid}: no signed apt index (InRelease, or Release + Release.gpg)")
            for n in ("InRelease", "Release", "Release.gpg"):
                if n in files:
                    with open(pl.p(f"{up}/{n}"), "wb") as f:
                        f.write(files[n])
                elif os.path.exists(pl.p(f"{up}/{n}")):
                    os.remove(pl.p(f"{up}/{n}"))   # an older copy would no longer match the repo
        # The detached pair first when it's there, else InRelease (both list the same index hashes).
        idx = "Release" if pl.have(f"{up}/Release") and pl.have(f"{up}/Release.gpg") else "InRelease"
        if not pl.have(f"{up}/{idx}"):
            raise IOError(f"no apt index for {sid} (offline and none cached)")
        text = open(pl.p(f"{up}/{idx}"), encoding="utf-8", errors="replace").read()
        sha = {}
        insha = False
        for line in text.splitlines():
            if line.startswith("SHA256:"): insha = True; continue
            if insha:
                if not line.startswith(" "): insha = False; continue
                h, sz, name = line.split(); sha[name] = (h, int(sz))
        for comp in comps:
            for ext, dec in ((".xz", lzma.decompress), (".gz", gzip.decompress), (".bz2", bz2.decompress), ("", lambda b: b)):
                name = f"{comp}/binary-amd64/Packages{ext}"
                if name not in sha:
                    continue
                rel = f"{up}/{comp}-binary-amd64-Packages{ext}"
                if not (pl.have(rel) and hashlib.sha256(open(pl.p(rel), "rb").read()).hexdigest() == sha[name][0]):
                    if a.no_fetch:
                        raise IOError(f"{sid} {name}: not cached")
                    fetch(f"{base}/dists/{suite}/{name}", pl.p(rel), sha256=sha[name][0], quiet=True)
                for st in parse_stanzas(dec(open(pl.p(rel), "rb").read()).decode("utf-8", "replace")):
                    st["_base"] = base; st["_src"] = sid
                    all_st.append(st)
                break
        say(f"OK apt index {sid} ({kind} key)")
    for name, url in CLAUDE_KEYS.items():
        rel = f"apt/keys/{name}"
        if not a.no_fetch:
            os.makedirs(pl.p("apt/keys"), exist_ok=True)
            with open(pl.p(rel), "wb") as f:
                f.write(get_bytes(url))
    return all_st


def resolve(stanzas, wanted, with_required=True):
    best, provides = {}, {}
    for st in stanzas:
        if st.get("Architecture") not in ("amd64", "all"):
            continue
        n = st["Package"]
        if n not in best or vercmp(st["Version"], best[n]["Version"]) > 0:
            best[n] = st
    for n, st in best.items():
        for p in re.split(r"\s*,\s*", st.get("Provides", "")):
            if p:
                provides.setdefault(re.sub(r"\s*\(.*", "", p).split(":")[0], []).append(n)
    todo = list(wanted)
    if with_required:  # mmdebstrap (launcher OS) needs the essential + required base too
        todo += [n for n, st in best.items() if st.get("Essential") == "yes" or st.get("Priority") == "required"]
    chosen, unresolved = {}, []
    while todo:
        n = todo.pop()
        if n in chosen:
            continue
        if n not in best:
            if n in provides:
                n = sorted(provides[n])[0]
                if n in chosen:
                    continue
            else:
                unresolved.append(n); continue
        st = best[n]; chosen[n] = st
        for field in ("Pre-Depends", "Depends"):
            for clause in filter(None, re.split(r"\s*,\s*", st.get(field, "").replace("\n", " "))):
                alts = [re.sub(r"\s*\(.*?\)|\s*\[.*?\]|:\w+", "", x).strip() for x in clause.split("|")]
                if any(x in chosen for x in alts):
                    continue
                pick = next((x for x in alts if x in best), None) or next((x for x in alts if x in provides), None)
                if pick:
                    todo.append(pick)
                else:
                    unresolved.append(f"{n} -> {clause}")
    return chosen, unresolved


def item_apt(pl, a):
    try:
        stanzas = load_sources(pl, a)
    except Exception as e:  # noqa: BLE001
        say(f"WARN apt: {e}")
        if not pl.have("apt/Packages"):
            pl.missing.append(("apt packages (MAME, QEMU, OVMF, swtpm, LUKS/LVM/TPM tools, rEFInd, Claude ...)", ARCHIVE, "~3-4 GB"))
        return
    wanted = PKG_LIVE + PKG_HOST + PKG_CLAUDE + PKG_LAUNCHER + (PKG_AI if a.ai else [])
    chosen, unresolved = resolve(stanzas, wanted)
    hard = [u for u in unresolved if "->" not in u]
    for u in unresolved:
        say(f"WARN apt unresolved: {u}")
    if hard:
        pl.missing.append(("apt packages not found in any source: " + " ".join(sorted(set(hard))), ARCHIVE, "?"))
    os.makedirs(pl.p("apt/pool"), exist_ok=True)
    total = sum(int(st["Size"]) for st in chosen.values())
    say(f"INFO apt: {len(chosen)} packages, {human(total)}")
    jobs, done = [], [0]
    have_pool = set(os.listdir(pl.p("apt/pool")))

    def get(st):
        fn = os.path.basename(st["Filename"])
        rel = f"apt/pool/{fn}"
        if fn in have_pool and os.path.getsize(pl.p(rel)) == int(st["Size"]) and pl.known_hash(rel) == st["SHA256"]:
            pass
        elif a.no_fetch:
            raise IOError(f"{fn} not in the pool (offline)")
        else:
            fetch(f"{st['_base']}/{st['Filename']}", pl.p(rel), size=int(st["Size"]), sha256=st["SHA256"], quiet=True)
            pl.record(rel, st["SHA256"], st["_src"])
        done[0] += int(st["Size"])
        progress("apt packages", done[0], total)
        return fn

    with ThreadPoolExecutor(4) as ex:
        keep = set(ex.map(get, chosen.values()))
    for fn in have_pool - keep:  # refresh: superseded versions go
        if fn.endswith(".deb"):
            os.remove(pl.p(f"apt/pool/{fn}")); pl.drop(f"apt/pool/{fn}")
    out = []
    for n in sorted(chosen):
        raw = chosen[n]["_raw"]
        raw = re.sub(r"(?m)^Filename: .*$", f"Filename: pool/{os.path.basename(chosen[n]['Filename'])}", raw)
        out.append(raw)
    data = ("\n\n".join(out) + "\n").encode()
    with open(pl.p("apt/Packages"), "wb") as f:
        f.write(data)
    with open(pl.p("apt/Packages.gz"), "wb") as raw_f, gzip.GzipFile("", "wb", 9, raw_f, mtime=0) as f:
        f.write(data)   # mtime=0: the same index gives the same bytes on every pass
    for rel in ("apt/Packages", "apt/Packages.gz"):   # rewritten just now: hash them now, never a stale cached hash
        pl.record(rel, sha256_file(pl.p(rel), rel), "built here (apt index)")
    with open(pl.p("apt/sources.json"), "w", encoding="utf-8") as f:
        json.dump([{"id": s[0], "url": s[1], "suite": s[2], "components": s[3], "keyring": s[4]} for s in APT_SOURCES], f, indent=1)
    say(f"OK apt repo: {len(chosen)} packages, {human(total)}")


# ---------------------------------------------------------------- commands
def cmd_verify(pl):
    sums = pl.p("SHA256SUMS")
    if not os.path.exists(sums):
        say("FAIL no SHA256SUMS"); return 1
    with open(sums, encoding="ascii") as f: lines = [l.split(None, 1) for l in f.read().splitlines() if l.strip()]
    total = sum(os.path.getsize(pl.p(r.strip())) for _, r in lines if pl.have(r.strip()))
    done, bad = 0, 0
    for sha, rel in lines:
        rel = rel.strip()
        if not pl.have(rel):
            say(f"FAIL missing {rel}"); bad += 1; continue
        h = hashlib.sha256()
        with open(pl.p(rel), "rb") as f:
            while True:
                b = f.read(8 << 20)
                if not b: break
                h.update(b); done += len(b)
                progress("verify payload", done, total)
        if h.hexdigest() != sha:
            say(f"FAIL MISMATCH {rel}"); bad += 1
    say(f"{'OK' if not bad else 'FAIL'} verify: {len(lines) - bad}/{len(lines)} files")
    return 0 if not bad else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["build", "refresh", "verify", "status"])
    ap.add_argument("root")
    ap.add_argument("--from", dest="dirs", action="append", default=[], help="folders with local copies to reuse")
    ap.add_argument("--rom", default="", help="your dkong.zip (Stage 0 passes the one it already checked)")
    ap.add_argument("--no-fetch", action="store_true", help="never touch the network")
    ap.add_argument("--ai", action="store_true", help="include the optional AI stack (Ollama, models)")
    ap.add_argument("--macinst", default="", help="the stick's DBXMACINST partition: the macOS full installer goes there")
    ap.add_argument("--practice", action="store_true", help="practice build (a disk image): a test answer file (autounattend.e2e.xml) wins")
    ap.add_argument("--only", default="", help="comma list of items (ubuntu,windows,virtio,macos,mame,claude,apt,ai)")
    a = ap.parse_args()
    global PAYLOAD_PL
    pl = PAYLOAD_PL = Payload(a.root)
    os.makedirs(pl.root, exist_ok=True)
    a.mi = Payload(a.macinst) if a.macinst else None
    if a.cmd == "verify":
        sys.exit(cmd_verify(pl))
    if a.cmd == "status":
        a.no_fetch = True
    items = {"ubuntu": item_ubuntu, "windows": item_windows, "virtio": item_virtio, "macos": item_macos,
             "mame": item_mame_rom, "claude": item_claude, "apt": item_apt, "ai": item_ai}
    only = [x for x in a.only.split(",") if x] or list(items)
    for name in only:
        say(f"STEP {name}")
        try:
            items[name](pl, a)
        except Exception as e:  # noqa: BLE001
            say(f"FAIL {name}: {e}")
            pl.missing.append((name, "see log", "?"))
    if a.cmd != "status":
        pl.write()
        if a.mi and ("macos" in only):
            a.mi.write()
    for what, src, size in pl.missing:
        say(f"MISSING {what} | {src} | {size}")
    sys.exit(2 if pl.missing else 0)


if __name__ == "__main__":
    main()
