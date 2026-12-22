#!/usr/bin/env python3
"""Tests for tools/payload.py's own logic: the SHA256SUMS index, reusing local copies, resumable downloads (from a
throwaway server on 127.0.0.1), the Windows ISO test, --only and verify. No internet, no stick.
python3 -I -m unittest tests/test_payload.py   (or: python3 -I tests/test_payload.py)"""
import contextlib, hashlib, http.server, importlib.util, io, os, shutil, sys, tempfile, threading, time, unittest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location("payload", os.path.join(REPO, "tools", "payload.py"))
pay = importlib.util.module_from_spec(spec); spec.loader.exec_module(pay)
for v in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY"): os.environ.pop(v, None)   # the test server is local
sha = lambda b: hashlib.sha256(b).hexdigest()


def read(path, mode="rb"):
    with open(path, mode) as f: return f.read()


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f: f.write(data)
    return path


def quiet(fn, *a, **k):
    out = io.StringIO()
    with contextlib.redirect_stdout(out): r = fn(*a, **k)
    return r, out.getvalue()


class Tmp(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(); self.root = os.path.join(self.d, "payload"); os.makedirs(self.root)
    def tearDown(self): shutil.rmtree(self.d, ignore_errors=True)


class TestIndex(Tmp):
    def test_write_lists_files_but_not_private_parts_or_itself(self):
        write(os.path.join(self.root, "ubuntu", "u.iso"), b"ubuntu")
        write(os.path.join(self.root, "my file.txt"), b"spaces")
        write(os.path.join(self.root, "private", "msdm.bin"), b"secret")
        write(os.path.join(self.root, "macos", "big.pkg.part"), b"half")
        pl = pay.Payload(self.root); quiet(pl.write)
        lines = read(os.path.join(self.root, "SHA256SUMS"), "r").splitlines()
        self.assertEqual(lines, [f"{sha(b'spaces')}  my file.txt", f"{sha(b'ubuntu')}  ubuntu/u.iso"])
        self.assertEqual(read(os.path.join(self.root, "SHA256SUMS")).count(b"\r"), 0)

    def test_cached_hash_follows_size_and_mtime_and_stale_entries_go(self):
        f = write(os.path.join(self.root, "a.bin"), b"one")
        pl = pay.Payload(self.root); quiet(pl.write)
        self.assertEqual(pay.Payload(self.root).known_hash("a.bin"), sha(b"one"))
        write(f, b"two!"); os.utime(f, (time.time() + 5, time.time() + 5))
        pl = pay.Payload(self.root); self.assertIsNone(pl.known_hash("a.bin"))
        quiet(pl.write); self.assertIn(sha(b"two!"), read(os.path.join(self.root, "SHA256SUMS"), "r"))
        os.remove(f); pl = pay.Payload(self.root); quiet(pl.write)
        self.assertNotIn("a.bin", pay.Payload(self.root).meta["hashes"])

    def test_verify_finds_missing_and_changed_files(self):
        write(os.path.join(self.root, "a"), b"aaa"); write(os.path.join(self.root, "b"), b"bbb")
        pl = pay.Payload(self.root); quiet(pl.write)
        self.assertEqual(quiet(pay.cmd_verify, pl)[0], 0)
        write(os.path.join(self.root, "a"), b"AAA"); os.remove(os.path.join(self.root, "b"))
        rc, out = quiet(pay.cmd_verify, pay.Payload(self.root))
        self.assertEqual(rc, 1); self.assertIn("FAIL MISMATCH a", out); self.assertIn("FAIL missing b", out)


class TestLocalCopies(Tmp):
    def test_find_local_pattern_size_skips_and_newest_first(self):
        src = os.path.join(self.d, "Downloads")
        old = write(os.path.join(src, "x", "virtio-win-0.1.iso"), b"o" * 200)
        new = write(os.path.join(src, "virtio-win-0.2.iso"), b"n" * 200)
        write(os.path.join(src, "tiny", "virtio-win-small.iso"), b"s")
        write(os.path.join(src, "venv", "virtio-win-venv.iso"), b"v" * 200)
        os.utime(old, (1, 1))
        self.assertEqual(pay.find_local([src, os.path.join(self.d, "nope")], r"virtio-win.*\.iso", 100), [new, old])

    def test_place_copies_skips_same_bytes_and_refuses_a_bad_hash(self):
        src = write(os.path.join(self.d, "in", "f.iso"), b"payload bytes")
        pl = pay.Payload(self.root)
        self.assertEqual(quiet(pay.place, pl, src, "x/f.iso", sha(b"payload bytes"))[0], sha(b"payload bytes"))
        self.assertEqual(read(pl.p("x/f.iso")), b"payload bytes")
        r, out = quiet(pay.place, pl, src, "x/f.iso"); self.assertIn("already in the payload", out)
        bad = write(os.path.join(self.d, "in", "g.iso"), b"other")
        r, out = quiet(pay.place, pl, bad, "x/g.iso", sha(b"expected"))
        self.assertIsNone(r); self.assertFalse(pl.have("x/g.iso")); self.assertIn("MISMATCH", out)

    def test_place_trusts_a_recorded_sidecar_hash(self):
        src = write(os.path.join(self.d, "in", "Install.pkg"), b"big installer")
        write(src + ".sha256", f"{'f' * 64}  Install.pkg\n".encode())
        pl = pay.Payload(self.root); r, out = quiet(pay.place, pl, src, "macos/Install.pkg")
        self.assertEqual(r, "f" * 64); self.assertIn("recorded SHA256", out)

    def test_is_windows_iso_by_volume_label(self):
        def iso(name, label):
            b = bytearray(0x8028 + 32); b[0x8028:0x8028 + len(label)] = label.ljust(32).encode(); return write(os.path.join(self.d, name), bytes(b))
        self.assertTrue(pay.is_windows_iso(iso("anything.iso", "CCCOMA_X64FRE_EN-US_DV9")))
        self.assertFalse(pay.is_windows_iso(iso("Win11.iso", "Ubuntu 24.04.3 LTS amd64")))
        self.assertTrue(pay.is_windows_iso(iso("Win11_25H2.iso", "")))       # no label: the name decides
        self.assertFalse(pay.is_windows_iso(os.path.join(self.d, "missing.iso")))


class Handler(http.server.BaseHTTPRequestHandler):
    body = b""; cut = None   # cut: stop after this many bytes on the first full request (a server hanging up early)
    def log_message(self, *a): pass
    def do_GET(self):
        b, start = Handler.body, 0
        rng = self.headers.get("Range")
        if rng: start = int(rng.split("=")[1].split("-")[0]); self.send_response(206)
        else: self.send_response(200)
        self.send_header("Content-Length", str(len(b) - start)); self.end_headers()
        data = b[start:]
        if Handler.cut is not None and not rng: data, Handler.cut = data[:Handler.cut], None
        self.wfile.write(data)


class TestFetch(Tmp):
    def setUp(self):
        super().setUp()
        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.srv.server_address[1]}/f.bin"
        pay.time.sleep = lambda s: None   # no waits between retries
    def tearDown(self): self.srv.shutdown(); super().tearDown()

    def test_download_checks_the_hash(self):
        Handler.body = os.urandom(3 << 20); dest = os.path.join(self.root, "d", "f.bin")
        r, _ = quiet(pay.fetch, self.url, dest, sha256=sha(Handler.body))
        self.assertEqual(r, sha(Handler.body)); self.assertEqual(read(dest), Handler.body)
        self.assertFalse(os.path.exists(dest + ".part"))

    def test_a_short_read_resumes_instead_of_counting_as_finished(self):
        Handler.body = os.urandom(2 << 20); Handler.cut = 700_000; dest = os.path.join(self.root, "f.bin")
        r, out = quiet(pay.fetch, self.url, dest)
        self.assertIn("short read", out); self.assertEqual(read(dest), Handler.body)

    def test_a_wrong_hash_deletes_the_download(self):
        Handler.body = b"x" * 1000; dest = os.path.join(self.root, "f.bin")
        with self.assertRaises(IOError): quiet(pay.fetch, self.url, dest, sha256=sha(b"y"))
        self.assertFalse(os.path.exists(dest)); self.assertFalse(os.path.exists(dest + ".part"))


class TestMain(Tmp):
    def run_main(self, *args):
        old = sys.argv; sys.argv = ["payload.py", *args]
        out, rc = io.StringIO(), None
        try:
            with contextlib.redirect_stdout(out):
                try: pay.main()
                except SystemExit as e: rc = e.code
            return rc, out.getvalue()
        finally: sys.argv = old

    def test_only_and_no_fetch_report_whats_missing_without_crashing(self):
        rc, out = self.run_main("build", self.root, "--no-fetch", "--only", "ubuntu,windows,virtio")
        self.assertEqual(rc, 2)
        self.assertNotIn("FAIL ubuntu", out)   # an empty payload has no ubuntu/ folder yet: still just "missing"
        for what in ("Ubuntu 24.04 desktop ISO", "Windows 11 ISO", "virtio-win.iso"): self.assertIn(f"MISSING {what}", out)
        self.assertNotIn("STEP macos", out)

    def test_answer_file_and_local_iso_go_in(self):
        src = os.path.join(self.d, "Downloads")
        write(os.path.join(src, "autounattend.xml"), b"<unattend/>"); write(os.path.join(src, "autounattend.e2e.xml"), b"<e2e/>")
        rc, out = self.run_main("build", self.root, "--no-fetch", "--only", "windows", "--from", src)
        self.assertEqual(read(os.path.join(self.root, "windows", "autounattend.xml")), b"<e2e/>")   # the test one wins
        self.assertIn("MISSING Windows 11 ISO", out)


if __name__ == "__main__":
    unittest.main()
