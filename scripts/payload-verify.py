#!/usr/bin/env python3
"""Check the payload's offline apt repo against the signed upstream indexes, before apt trusts it.

  payload-verify.py PAYLOAD_ROOT CLAUDE_FINGERPRINT

1. gpgv: each apt/upstream/<id>/InRelease is signed by Ubuntu's archive key (from this live system's own
   ubuntu-keyring) or by Anthropic's key (apt/keys/*.asc, accepted only if its fingerprint is CLAUDE_FINGERPRINT).
2. every cached upstream Packages file matches the SHA256 its InRelease lists.
3. every stanza of the flat apt/Packages is byte-for-byte a stanza of a signed upstream index (Filename aside),
   so each .deb's SHA256 (checked by apt itself at install, and by SHA256SUMS before that) traces to a signature.
Prints OK/FAIL lines; exit 0 only if everything checks out.
"""
import bz2, glob, gzip, hashlib, json, lzma, os, re, subprocess, sys, tempfile

root, fpr = sys.argv[1], sys.argv[2].upper()
apt = os.path.join(root, "apt")
UBUNTU_KEYRING = "/usr/share/keyrings/ubuntu-archive-keyring.gpg"
bad = 0


def fail(m):
    global bad
    bad += 1
    print("FAIL", m, flush=True)


tmp = tempfile.mkdtemp()
claude_kr = os.path.join(tmp, "claude.gpg")
for asc in sorted(glob.glob(os.path.join(apt, "keys", "*.asc"))):
    out = subprocess.run(["gpg", "--batch", "--with-colons", "--show-keys", asc], capture_output=True, text=True).stdout
    fprs = [l.split(":")[9] for l in out.splitlines() if l.startswith("fpr:")]
    if fpr not in fprs:
        fail(f"{os.path.basename(asc)}: fingerprint is not Anthropic's: not trusted")
        continue
    with open(asc, "rb") as i:
        der = subprocess.run(["gpg", "--batch", "--dearmor"], input=i.read(), capture_output=True).stdout
    with open(claude_kr, "ab") as o:
        o.write(der)
    print("OK key", os.path.basename(asc), "fingerprint matches", flush=True)

sources = json.load(open(os.path.join(apt, "sources.json")))
signed = set()
for s in sources:
    up = os.path.join(apt, "upstream", s["id"])
    inrel = os.path.join(up, "InRelease")
    kr = UBUNTU_KEYRING if s["keyring"] == "ubuntu" else claude_kr
    if not os.path.exists(kr):
        fail(f"{s['id']}: no keyring {kr}")
        continue
    # InRelease, or Release + detached Release.gpg: either is fine if its signature verifies (run 23: claude-desktop's
    # InRelease had a BAD signature, its Release.gpg was good; apt itself would also fall back to that pair).
    rel = os.path.join(up, "Release")
    tries = []
    if os.path.exists(inrel):
        tries.append((inrel, ["gpgv", "--keyring", kr, inrel]))
    if os.path.exists(rel) and os.path.exists(rel + ".gpg"):
        tries.append((rel, ["gpgv", "--keyring", kr, rel + ".gpg", rel]))
    good, why = None, ""
    for f, cmd in tries:
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode == 0:
            good = f
            break
        why = why or (r.stderr.strip().splitlines() or [""])[-1]   # gpgv's reason, e.g. an expired key
    if not good:
        fail(f"{s['id']}: no index signature verifies ({', '.join(os.path.basename(f) for f, _ in tries) or 'none cached'})"
             + (f": {why}" if why else ""))
        continue
    if good == rel and os.path.exists(inrel):
        print(f"OK {s['id']}: InRelease signature is bad, the detached Release.gpg verifies: using Release", flush=True)
    inrel = good
    text = open(inrel, encoding="utf-8", errors="replace").read()
    sums, insha = {}, False
    for line in text.splitlines():
        if line.startswith("SHA256:"):
            insha = True
            continue
        if insha:
            if not line.startswith(" "):
                insha = False
                continue
            h, _, name = line.split()
            sums[name] = h
    for f in sorted(os.listdir(up)):
        m = re.fullmatch(r"(.+)-binary-amd64-Packages(\.xz|\.gz|\.bz2|)", f)
        if not m:
            continue
        name = f"{m.group(1)}/binary-amd64/Packages{m.group(2)}"
        data = open(os.path.join(up, f), "rb").read()
        if hashlib.sha256(data).hexdigest() != sums.get(name):
            fail(f"{s['id']} {name}: hash does not match its signed InRelease")
            continue
        dec = {".xz": lzma.decompress, ".gz": gzip.decompress, ".bz2": bz2.decompress, "": lambda b: b}[m.group(2)]
        for block in re.split(r"\n\s*\n", dec(data).decode("utf-8", "replace")):
            b = re.sub(r"(?m)^Filename: .*\n?", "", block.strip("\n"))
            if b:
                signed.add(hashlib.sha256(b.encode()).hexdigest())
    print("OK signed index", s["id"], flush=True)

n = 0
for block in re.split(r"\n\s*\n", open(os.path.join(apt, "Packages"), encoding="utf-8").read()):
    b = re.sub(r"(?m)^Filename: .*\n?", "", block.strip("\n"))
    if not b:
        continue
    n += 1
    if hashlib.sha256(b.encode()).hexdigest() not in signed:
        fail("package not from a signed index: " + re.search(r"(?m)^Package: (.*)$", b).group(1))
print(("OK" if not bad else "FAIL"), f"apt repo: {n} packages traced to signed indexes", flush=True)
sys.exit(1 if bad else 0)
