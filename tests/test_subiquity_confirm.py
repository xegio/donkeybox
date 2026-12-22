#!/usr/bin/env python3
"""Tests for scripts/subiquity-confirm.py against a stand-in installer service on a Unix socket: it presses Install only
when the storage plan writes to exactly the disk DonkeyBox prepared.   python3 -I tests/test_subiquity_confirm.py"""
import http.server, json, os, socketserver, subprocess, sys, tempfile, threading, unittest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CONFIRM = os.path.join(REPO, "scripts", "subiquity-confirm.py")
TARGET = "/dev/nvme0n1"


def part(**k): return {"$type": "Partition", **k}


def plan(*disks, status="DONE"): return {"status": status, "disks": list(disks)}


GOOD = plan({"path": TARGET, "preserve": True, "ptable": "gpt",
             "partitions": [part(mount="/boot/efi", preserve=True), part(format="ext4", mount="/", preserve=False), {"$type": "Gap"}]},
            {"path": "/dev/sda", "preserve": True, "ptable": "gpt", "partitions": [part(preserve=True)]})


class Svc(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True


class T(unittest.TestCase):
    def serve(self, state, storage, confirm_code=200):
        self.confirmed = []
        test = self
        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a): pass
            def address_string(self): return "unix"
            def reply(self, code, body):
                b = json.dumps(body).encode() if body is not None else b""
                self.send_response(code); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
            def do_GET(self):
                self.reply(200, {"state": state} if self.path == "/meta/status" else storage)
            def do_POST(self):
                test.confirmed.append(self.path); self.reply(confirm_code, None)
        d = tempfile.mkdtemp(); sock = os.path.join(d, "socket")
        srv = Svc(sock, H); threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.shutdown)
        return sock

    def run_it(self, sock, timeout="5"):
        p = subprocess.run([sys.executable, "-I", CONFIRM, TARGET, timeout], capture_output=True, text=True,
                           env=dict(os.environ, DBX_SUBIQUITY_SOCK=sock), timeout=60)
        return p.returncode, p.stdout

    def test_confirms_when_only_the_target_is_written(self):
        rc, out = self.run_it(self.serve("NEEDS_CONFIRMATION", GOOD))
        self.assertEqual(rc, 0, out); self.assertEqual(len(self.confirmed), 1); self.assertIn("installing to", out)

    def test_refuses_when_another_disk_gets_a_filesystem(self):
        bad = json.loads(json.dumps(GOOD)); bad["disks"][1]["partitions"][0] = part(format="ext4", mount="/srv", preserve=False)
        rc, out = self.run_it(self.serve("NEEDS_CONFIRMATION", bad))
        self.assertEqual(rc, 1); self.assertEqual(self.confirmed, []); self.assertIn("/dev/sda", out)

    def test_refuses_when_another_disk_gets_a_new_partition_table(self):
        bad = json.loads(json.dumps(GOOD)); bad["disks"][1].update(preserve=False, partitions=[])
        rc, out = self.run_it(self.serve("NEEDS_CONFIRMATION", bad))
        self.assertEqual(rc, 1); self.assertEqual(self.confirmed, [])

    def test_refuses_when_another_disk_is_wiped(self):
        bad = json.loads(json.dumps(GOOD)); bad["disks"][1]["wipe"] = "superblock"
        rc, out = self.run_it(self.serve("NEEDS_CONFIRMATION", bad))
        self.assertEqual(rc, 1); self.assertEqual(self.confirmed, [])

    def test_refuses_when_the_target_is_not_in_the_plan(self):
        rc, out = self.run_it(self.serve("NEEDS_CONFIRMATION", plan({"path": "/dev/sda", "partitions": [part(mount="/")]})))
        self.assertEqual(rc, 1); self.assertEqual(self.confirmed, [])

    def test_storage_not_ready_or_confirm_refused(self):
        rc, _ = self.run_it(self.serve("NEEDS_CONFIRMATION", dict(GOOD, status="PROBING")))
        self.assertEqual(rc, 1); self.assertEqual(self.confirmed, [])
        rc, out = self.run_it(self.serve("NEEDS_CONFIRMATION", GOOD, confirm_code=500))
        self.assertEqual(rc, 1); self.assertIn("HTTP 500", out)

    def test_already_running_is_fine_and_never_asking_times_out(self):
        rc, out = self.run_it(self.serve("RUNNING", GOOD)); self.assertEqual(rc, 0); self.assertIn("already past", out)
        rc, out = self.run_it(self.serve("WAITING", GOOD), timeout="4"); self.assertEqual(rc, 1); self.assertIn("never asked", out)


if __name__ == "__main__":
    unittest.main()
