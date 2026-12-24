#!/usr/bin/env python3
"""Tests for scripts/payload-verify.py, the check that the stick's offline apt repo traces back to signed indexes.
Makes a throwaway signing key (gpg, temporary home folder), signs a small index with it the way apt repos are signed,
and checks the good case and each way the check must fail.   python3 -I tests/test_payload_verify.py   (needs gpg, gpgv)"""
import gzip, hashlib, json, os, shutil, subprocess, sys, tempfile, unittest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VERIFY = os.path.join(REPO, "scripts", "payload-verify.py")
STANZAS = ["Package: claude-code\nVersion: 2.1.0\nArchitecture: amd64\nFilename: pool/main/c/claude-code_2.1.0_amd64.deb\n"
           "Size: 1000\nSHA256: " + "a" * 64 + "\n",
           "Package: claude-desktop\nVersion: 1.0.0\nArchitecture: amd64\nFilename: pool/main/c/claude-desktop_1.0.0_amd64.deb\n"
           "Size: 2000\nSHA256: " + "b" * 64 + "\n"]


@unittest.skipUnless(shutil.which("gpg") and shutil.which("gpgv"), "needs gpg and gpgv")
class T(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.home = tempfile.mkdtemp(); os.chmod(cls.home, 0o700)
        cls.env = dict(os.environ, GNUPGHOME=cls.home)
        def key(name):
            subprocess.run(["gpg", "--batch", "--pinentry-mode", "loopback", "--passphrase", "", "--quick-gen-key",
                            f"{name} <{name}@example.invalid>", "ed25519", "sign", "never"], env=cls.env, check=True, capture_output=True)
            out = subprocess.run(["gpg", "--batch", "--with-colons", "--list-keys", name], env=cls.env, capture_output=True, text=True).stdout
            return [l.split(":")[9] for l in out.splitlines() if l.startswith("fpr:")][0]
        cls.fpr, cls.other = key("dbx-test-signer"), key("dbx-test-stranger")

    @classmethod
    def tearDownClass(cls):
        subprocess.run(["gpgconf", "--kill", "all"], env=cls.env, capture_output=True)
        shutil.rmtree(cls.home, ignore_errors=True)

    def build(self, stanzas=STANZAS, flat=None, signer=None, bad_inrelease=False, packages_hash=None):
        root = tempfile.mkdtemp(); apt = os.path.join(root, "apt"); up = os.path.join(apt, "upstream", "claude-code")
        os.makedirs(up); os.makedirs(os.path.join(apt, "keys"))
        with open(os.path.join(apt, "keys", "claude-code.asc"), "wb") as f:
            f.write(subprocess.run(["gpg", "--batch", "--armor", "--export", self.fpr], env=self.env, capture_output=True, check=True).stdout)
        data = gzip.compress("\n".join(stanzas).encode(), mtime=0)
        with open(os.path.join(up, "main-binary-amd64-Packages.gz"), "wb") as f: f.write(data)
        rel = (f"Origin: test\nSuite: stable\nSHA256:\n {packages_hash or hashlib.sha256(data).hexdigest()} {len(data)} "
               f"main/binary-amd64/Packages.gz\n")
        with open(os.path.join(up, "Release"), "w") as f: f.write(rel)
        signer = signer or self.fpr
        sign = lambda args, inp: subprocess.run(["gpg", "--batch", "--yes", "--pinentry-mode", "loopback", "--passphrase", "",
                                                 "--local-user", signer, *args], input=inp, env=self.env, capture_output=True, check=True).stdout
        inrel = sign(["--clearsign"], rel.encode())
        if bad_inrelease: inrel = inrel.replace(b"Suite: stable", b"Suite: stablX")   # text changed after signing
        with open(os.path.join(up, "InRelease"), "wb") as f: f.write(inrel)
        with open(os.path.join(up, "Release.gpg"), "wb") as f: f.write(sign(["--detach-sign"], rel.encode()))
        flat = flat if flat is not None else [s.replace("pool/main/c/", "pool/") for s in stanzas]
        with open(os.path.join(apt, "Packages"), "w") as f: f.write("\n".join(flat))
        with open(os.path.join(apt, "sources.json"), "w") as f:
            json.dump([{"id": "claude-code", "url": "https://x", "suite": "stable", "components": ["main"], "keyring": "claude"}], f)
        return root

    def verify(self, root, fpr=None):
        p = subprocess.run([sys.executable, "-I", VERIFY, root, fpr or self.fpr], env=self.env, capture_output=True, text=True)
        return p.returncode, p.stdout

    def test_good_repo_passes(self):
        rc, out = self.verify(self.build())
        self.assertEqual(rc, 0, out); self.assertIn("2 packages traced", out)

    def test_a_changed_package_fails(self):
        flat = [STANZAS[0].replace("a" * 64, "c" * 64), STANZAS[1]]
        rc, out = self.verify(self.build(flat=flat))
        self.assertEqual(rc, 1); self.assertIn("package not from a signed index: claude-code", out)

    def test_a_key_with_another_fingerprint_is_not_trusted(self):
        rc, out = self.verify(self.build(), fpr=self.other)
        self.assertEqual(rc, 1); self.assertIn("not Anthropic's", out)

    def test_signed_by_someone_else_is_a_signature_only_failure(self):
        # The stand-in for a key that expired or was replaced since the stick was built (gpgv itself ignores expiry):
        # the packages still match that index, so exit 3 (DonkeyBox may ask), and no per-package FAIL lines (review N1).
        rc, out = self.verify(self.build(signer=self.other))
        self.assertEqual(rc, 3, out); self.assertIn("no index signature verifies", out)
        self.assertNotIn("package not from a signed index", out); self.assertNotIn("FAIL apt repo", out)
        self.assertIn("2 package(s) match its index", out)

    def test_signature_failure_plus_a_changed_package_is_a_hard_failure(self):
        flat = [STANZAS[0].replace("a" * 64, "c" * 64), STANZAS[1]]
        rc, out = self.verify(self.build(signer=self.other, flat=flat))
        self.assertEqual(rc, 1, out); self.assertIn("package not from a signed index: claude-code", out)

    def test_signature_failure_plus_a_packages_file_that_does_not_match_is_a_hard_failure(self):
        rc, out = self.verify(self.build(signer=self.other, packages_hash="0" * 64))
        self.assertEqual(rc, 1, out); self.assertIn("hash does not match", out)

    def test_many_packages_with_a_signature_failure_still_exit_3(self):
        # Over 64 KB of output in the old code flipped the answer through a pipe (review N1).
        many = [STANZAS[0].replace("claude-code", f"pkg{i}").replace("a" * 64, f"{i:064x}") for i in range(3000)]
        rc, out = self.verify(self.build(stanzas=many, signer=self.other))
        self.assertEqual(rc, 3, out[-500:]); self.assertIn("3000 package(s)", out)

    def test_bad_inrelease_falls_back_to_the_detached_signature(self):
        rc, out = self.verify(self.build(bad_inrelease=True))
        self.assertEqual(rc, 0, out); self.assertIn("Release.gpg verifies", out)

    def test_packages_file_that_does_not_match_its_signed_hash_fails(self):
        rc, out = self.verify(self.build(packages_hash="0" * 64))
        self.assertEqual(rc, 1); self.assertIn("hash does not match its signed InRelease", out)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--build"]:   # --build PAYLOAD good|othersig|othersig-changed: an apt/ folder for the shell tests
        T.setUpClass(); t = T("test_good_repo_passes"); mode = sys.argv[3]
        flat = [STANZAS[0].replace("a" * 64, "c" * 64), STANZAS[1]] if mode == "othersig-changed" else None
        root = t.build(signer=None if mode == "good" else t.other, flat=flat)
        shutil.rmtree(os.path.join(sys.argv[2], "apt"), ignore_errors=True)
        shutil.move(os.path.join(root, "apt"), os.path.join(sys.argv[2], "apt"))
        print(t.fpr, t.home)   # the shell test passes GNUPGHOME=home (same keys) and the fingerprint
    else:
        unittest.main()
