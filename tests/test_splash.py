"""The start-up splash: big art in a shrunken font (scripts/lib/ui.sh `splash`, the window's ui/splash file).
The window itself (GTK, VTE) can't run here, so its part is checked through its splash_scale() helper.
    python3 -I tests/test_splash.py
"""
import ast
import os
import subprocess
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
UI = os.path.join(ROOT, "scripts", "lib", "ui.sh")
WINDOW = os.path.join(ROOT, "scripts", "window", "donkeybox-window.py")
COLS, ROWS = 132, 40


def run(script, env=None, cols=80, lines=24):
    """Runs `splash` with ui.sh sourced; tput answers with the given terminal size."""
    with tempfile.TemporaryDirectory() as stub:
        tput = os.path.join(stub, "tput")
        with open(tput, "w") as f:
            f.write(f'#!/bin/sh\n[ "$1" = cols ] && echo {cols} || echo {lines}\n')
        os.chmod(tput, 0o755)
        e = {**os.environ, "PATH": stub + os.pathsep + os.environ["PATH"], "SPLASH_SECONDS": "0", "VERSION": "9.9.9-test",
             **(env or {})}
        r = subprocess.run(["bash", "-c", f'source "{UI}"; {script}'], capture_output=True, text=True, env=e, timeout=60)
    return r.returncode, r.stdout, r.stderr


class Art(unittest.TestCase):
    def test_art_fits_its_box_and_is_ascii_safe(self):
        for name in ("dkong", "pacman"):
            with open(os.path.join(ROOT, "scripts", "lib", f"splash-{name}.ans"), encoding="utf-8") as f:
                text = f.read()
            plain = __import__("re").sub(r"\033\[[0-9;]*m", "", text).splitlines()
            self.assertLessEqual(len(plain), ROWS, name)
            self.assertLessEqual(max(len(l) for l in plain), COLS, name)
            self.assertIn("@VERSION@", text, name)
            self.assertNotIn("\u15e7", text, "ᗧ is missing from DejaVu Sans Mono: sprites are block-drawn")

    def test_art_is_up_to_date_with_its_generator(self):
        with tempfile.TemporaryDirectory() as t:
            subprocess.run(["cp", "-r", os.path.join(ROOT, "tools"), os.path.join(ROOT, "VERSION"), t], check=True)
            os.makedirs(os.path.join(t, "scripts", "lib"))
            subprocess.run(["python3", "-I", os.path.join(t, "tools", "make-splash.py")], check=True, capture_output=True)
            for name in ("dkong", "pacman"):
                with open(os.path.join(t, "scripts", "lib", f"splash-{name}.ans"), encoding="utf-8") as a, \
                     open(os.path.join(ROOT, "scripts", "lib", f"splash-{name}.ans"), encoding="utf-8") as b:
                    self.assertEqual(a.read(), b.read(), f"run python3 tools/make-splash.py after changing the art ({name})")


class Shell(unittest.TestCase):
    def test_small_plain_terminal_shows_nothing(self):
        rc, out, _ = run("splash")
        self.assertEqual(rc, 0)
        self.assertEqual(out, "")

    def test_big_plain_terminal_shows_it_with_the_version(self):
        rc, out, _ = run("splash", cols=200, lines=60)
        self.assertEqual(rc, 0)
        self.assertIn("9.9.9-test", out)
        self.assertNotIn("@VERSION@", out)
        self.assertIn("█", out)
        self.assertTrue(out.endswith("\033[2J\033[3J\033[H\033[?25h"), "wiped, cursor back on, at the end")

    def test_pacman_art_with_bigsad(self):
        rc, out, _ = run("splash", env={"BIGSAD": "yes"}, cols=200, lines=60)
        self.assertIn("WAKA WAKA", out)
        rc, out, _ = run("splash", cols=200, lines=60)
        self.assertIn("BARRELS INCOMING", out)

    def test_off_switch(self):
        rc, out, _ = run("splash", env={"SPLASH": "no"}, cols=200, lines=60)
        self.assertEqual((rc, out), (0, ""))

    def test_window_asks_for_room_then_gives_it_back(self):
        with tempfile.TemporaryDirectory() as ui:
            open(os.path.join(ui, "active"), "w").close()
            # the window would grow the terminal: here tput still says 80 x 24, and the art is shown anyway
            rc, out, err = run(f'splash & sleep 0.5; cat "{ui}/splash"; wait', env={"DONKEYBOX_UI_DIR": ui})
            self.assertEqual(rc, 0, err)
            self.assertIn(f"{COLS} {ROWS}", out)
            self.assertIn("BARRELS INCOMING", out)
            self.assertFalse(os.path.exists(os.path.join(ui, "splash")), "removed when the splash ends")


class Window(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with open(WINDOW, encoding="utf-8") as f:
            tree = ast.parse(f.read())
        keep = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "splash_scale"]
        ns = {}
        exec(compile(ast.Module(body=keep, type_ignores=[]), WINDOW, "exec"), ns)
        cls.scale = staticmethod(ns["splash_scale"])

    def test_fits_the_limiting_side(self):
        # 1920 x 1040 px, 9 x 18 px cells: height limits (1040 / (40 * 18) = 1.44 -> capped at 1)
        self.assertEqual(self.scale("132 40", 9, 18, 1920, 1040), 1.0)
        s = self.scale("132 40", 18, 36, 1920, 1040)       # a big font: must shrink to the tighter side
        self.assertAlmostEqual(s, min(1920 / (132 * 18), 1040 / (40 * 36)))
        self.assertLess(s, 1.0)
        self.assertLessEqual(132 * 18 * s, 1920); self.assertLessEqual(40 * 36 * s, 1040)

    def test_never_unreadable_and_bad_specs_ignored(self):
        self.assertEqual(self.scale("1000 400", 9, 18, 800, 600), 0.3)
        for bad in ("", "wide", "132", "0 40", "132 -1"):
            self.assertIsNone(self.scale(bad, 9, 18, 800, 600), bad)
        self.assertIsNone(self.scale("132 40", 0, 18, 800, 600))


if __name__ == "__main__":
    unittest.main(verbosity=2)
