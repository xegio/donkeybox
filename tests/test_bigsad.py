"""The bigsad switch, version 1: `donkeybox bigsad` installs MAME but loads nothing into it, and the all-in-one window
shows a big frown where Donkey Kong would be. The real window (GTK, X11, MAME) can't run here, so the window's part is
checked through its own helper functions and the code that skips the game.
    python3 -I tests/test_bigsad.py
"""
import ast
import os
import subprocess
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DBX = os.path.join(ROOT, "scripts", "donkeybox.sh")
WINDOW = os.path.join(ROOT, "scripts", "window", "donkeybox-window.py")


def bash(script, *args, env=None):
    r = subprocess.run(["bash", "-c", script, "bash", *args], capture_output=True, text=True, cwd=ROOT, timeout=60,
                       env={**os.environ, **(env or {})})
    return r.returncode, r.stdout + r.stderr


PARSER = f'''usage() {{ echo USAGE; }}
eval "$(sed -n '/^FRESH=no CLI_CONF=""/,/^export BIGSAD=/p' '{DBX}')"
printf 'BIGSAD=%s WINDOW=%s\\n%s' "$BIGSAD" "${{WINDOW:-}}" "$CLI_CONF"
'''


class Switch(unittest.TestCase):
    def test_bigsad_on(self):
        for arg in ("bigsad", "--bigsad"):
            rc, out = bash(PARSER, arg)
            self.assertEqual(rc, 0, out)
            self.assertIn("BIGSAD=yes", out)
            self.assertIn("BIGSAD=yes\n", out.split("\n", 1)[1], "remembered across reboots with the other switches")

    def test_off_by_default_and_with_other_switches(self):
        rc, out = bash(PARSER)
        self.assertIn("BIGSAD=no", out)
        rc, out = bash(PARSER, "-n", "bigsad", "-t")
        self.assertEqual(rc, 0, out)
        self.assertIn("BIGSAD=yes WINDOW=no", out)
        self.assertIn("TEST_MODE=yes", out)

    def test_typo_still_refused(self):
        rc, out = bash(PARSER, "bigsadd")
        self.assertEqual(rc, 2)
        self.assertIn("Unknown option: bigsadd", out)

    def test_help_mentions_it(self):
        rc, out = bash(f"eval \"$(sed -n '/^usage() {{/,/^}}$/p' '{DBX}')\"; usage")
        self.assertIn("bigsad", out)


GAME = f'''eval "$(sed -n '/^p_donkey_kong() {{/,/^}}$/p' '{DBX}')"
pgrep() {{ return 1; }}; info() {{ echo "INFO $*"; }}; die() {{ echo "DIE $*"; exit 1; }}
run_apt() {{ echo "APT $*"; }}; find_roms() {{ echo "FIND_ROMS" >&2; return 1; }}
p_donkey_kong; echo "rc=$?"
'''


class GameStep(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory()
        self.ui = os.path.join(self.t.name, "ui")
        os.mkdir(self.ui)
        self.path = os.path.join(self.t.name, "bin")   # PATH with no mame, but bash and the tools sed needs
        os.mkdir(self.path)
        for tool in ("sed", "bash", "cat", "touch"):
            p = subprocess.run(["bash", "-c", f"command -v {tool}"], capture_output=True, text=True).stdout.strip()
            os.symlink(p, os.path.join(self.path, tool))

    def tearDown(self):
        self.t.cleanup()

    def run_game(self, bigsad):
        return bash(GAME, env={"BIGSAD": bigsad, "DONKEYBOX_UI_DIR": self.ui, "PATH": self.path})

    def test_bigsad_installs_mame_and_loads_nothing(self):
        rc, out = self.run_game("yes")
        self.assertIn("rc=0", out)
        self.assertIn("APT Install MAME install -y mame", out)
        self.assertNotIn("FIND_ROMS", out, "no ROM is looked for")
        self.assertNotIn("DIE", out)
        self.assertIn("big frown", out)
        self.assertTrue(os.path.exists(os.path.join(self.ui, "bigsad")), "the window is told to show the frown")

    def test_normal_run_still_needs_the_rom(self):
        rc, out = self.run_game("no")
        self.assertIn("FIND_ROMS", out)
        self.assertIn("DIE No dkong.zip found", out)
        self.assertFalse(os.path.exists(os.path.join(self.ui, "bigsad")))

    def test_live_start_skips_the_rom_check_only_for_bigsad(self):
        src = open(DBX).read()
        self.assertIn('[[ $BIGSAD == yes || -f $ROMS/dkong.zip ]] || die "No $ROMS/dkong.zip.', src)
        self.assertIn('DONKEYBOX_BIGSAD="$BIGSAD"', src, "the window gets the switch")


def window_helpers():
    tree = ast.parse(open(WINDOW).read())
    keep = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in ("bigsad_on", "placeholder_text")
            or isinstance(n, ast.Assign) and any(getattr(t, "id", "") in ("FROWN", "FROWN_CSS") for t in n.targets)]
    ns = {}
    exec(compile(ast.Module(body=keep, type_ignores=[]), WINDOW, "exec"), ns)
    methods = {n.name: n for c in tree.body if isinstance(c, ast.ClassDef) for n in c.body if isinstance(n, ast.FunctionDef)}
    return ns, methods


class Window(unittest.TestCase):
    ns, methods = window_helpers()

    def test_switch_from_env_or_flag_file(self):
        on = self.ns["bigsad_on"]
        self.assertTrue(on({"DONKEYBOX_BIGSAD": "yes"}, False))
        self.assertTrue(on({}, True))
        self.assertFalse(on({"DONKEYBOX_BIGSAD": "no"}, False))
        self.assertFalse(on({}, False))

    def test_frown_in_the_game_pane(self):
        text = self.ns["placeholder_text"]
        self.assertEqual(text(True), "\u2639\ufe0f")
        self.assertEqual(text(False), "Donkey Kong is on its way...")
        self.assertIn(b"#dbx-sad", self.ns["FROWN_CSS"])
        self.assertIn(b"font-size: 320px", self.ns["FROWN_CSS"])

    def test_game_never_pulled_in(self):
        first = self.methods["embed_game"].body[0]
        self.assertIsInstance(first, ast.If)
        self.assertEqual(ast.unparse(first.test), "self.bigsad")
        self.assertIsInstance(first.body[0], ast.Return)

    def test_end_message_back_to_normal_size(self):
        self.assertIn("self.placeholder.set_name('dbx-wait')", ast.unparse(self.methods["on_child_exit"]))


if __name__ == "__main__":
    unittest.main(verbosity=2)
