"""The bigsad switch: `donkeybox bigsad` swaps Donkey Kong for Pac-Man (game, banners, meters, sounds, dashboard,
cabinet). Without a pacman.zip that works, MAME is installed, nothing is loaded and the all-in-one window shows a big
frown where the game would be. The real window (GTK, X11, MAME) can't run here, so the window's part is checked through
its own helper functions and the code that skips the game.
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


GAME = f'''eval "$(sed -n '/^p_donkey_kong() {{/,/^}}$/p;/^_no_game() {{/,/^}}$/p' '{DBX}')"
pgrep() {{ return 1; }}; info() {{ echo "INFO $*"; }}; ok() {{ echo "OK $*"; }}; die() {{ echo "DIE $*"; exit 1; }}
dbx_theme() {{ [[ $BIGSAD == yes ]] && echo pacman || echo dkong; }}
run_apt() {{ echo "APT $*"; touch "$BIN/mame"; chmod +x "$BIN/mame"; }}
find_roms() {{ echo "FIND_ROMS ${{1:-dkong}}" >&2; [[ -n $ROMDIR && -f $ROMDIR/${{1:-dkong}}.zip ]] && echo "$ROMDIR"; }}
as_user() {{ echo "LAUNCH $*" >>"$LAUNCH"; }}
p_donkey_kong; wait; echo "rc=$?"
'''

FAKE_MAME = """#!/bin/bash
case $1 in -verifyroms) [[ ${MAME_GOOD:-yes} == yes ]] && echo "romset $2 is good" || { echo "romset $2 is bad"; exit 2; } ;;
  -version) echo "0.264 (fake)" ;; esac
"""


class GameStep(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory()
        self.ui = os.path.join(self.t.name, "ui")
        os.mkdir(self.ui)
        self.path = os.path.join(self.t.name, "bin")   # PATH with no mame, but bash and the tools the step needs
        os.mkdir(self.path)
        for tool in ("sed", "bash", "cat", "touch", "chmod", "tail", "cut", "mkdir", "cp"):
            p = subprocess.run(["bash", "-c", f"command -v {tool}"], capture_output=True, text=True).stdout.strip()
            os.symlink(p, os.path.join(self.path, tool))
        self.roms = os.path.join(self.t.name, "roms")
        os.mkdir(self.roms)
        self.repo = os.path.join(self.t.name, "kit")
        os.mkdir(self.repo)
        self.launch = os.path.join(self.t.name, "launch.txt")

    def tearDown(self):
        self.t.cleanup()

    def with_mame(self):
        m = os.path.join(self.path, "mame")
        with open(m, "w") as f:
            f.write(FAKE_MAME)
        os.chmod(m, 0o755)

    def rom(self, name):
        with open(os.path.join(self.roms, name), "wb") as f:
            f.write(b"PK\x05\x06" + b"\0" * 18)   # an empty zip: the fake MAME decides if it's good

    def run_game(self, bigsad, good="yes"):
        env = {"BIGSAD": bigsad, "DONKEYBOX_UI_DIR": self.ui, "PATH": self.path, "BIN": self.path, "ROMDIR": self.roms,
               "REPO": self.repo, "LAUNCH": self.launch, "LOG_FILE": os.path.join(self.t.name, "log"), "MAME_GOOD": good,
               "DASH_DIR": ""}
        return bash(GAME, env=env)

    def launched(self):
        return open(self.launch).read() if os.path.exists(self.launch) else ""

    def test_bigsad_without_pacman_rom_installs_mame_and_frowns(self):
        rc, out = self.run_game("yes")
        self.assertIn("rc=0", out)
        self.assertIn("APT Install MAME install -y mame", out)
        self.assertIn("FIND_ROMS pacman", out, "looks for Pac-Man, never for Donkey Kong")
        self.assertNotIn("FIND_ROMS dkong", out)
        self.assertNotIn("DIE", out)
        self.assertIn("big frown", out)
        self.assertIn("no pacman.zip", out)
        self.assertTrue(os.path.exists(os.path.join(self.ui, "nogame")), "the window is told to show the frown")
        self.assertEqual(self.launched(), "")

    def test_bigsad_with_pacman_rom_plays_pacman(self):
        self.with_mame()
        self.rom("pacman.zip")
        self.rom("puckman.zip")
        rc, out = self.run_game("yes")
        self.assertIn("rc=0", out)
        self.assertIn("OK Pac-Man is up", out)
        launch = self.launched()
        self.assertIn("DONKEYBOX_THEME=pacman", launch)
        self.assertIn(" pacman -rompath " + os.path.join(self.repo, "roms"), launch, "runs from the kit's copy")
        self.assertNotIn("dkong", launch)
        self.assertTrue(os.path.exists(os.path.join(self.repo, "roms", "pacman.zip")))
        self.assertTrue(os.path.exists(os.path.join(self.repo, "roms", "puckman.zip")), "a split set's parent comes along")
        self.assertFalse(os.path.exists(os.path.join(self.ui, "nogame")))

    def test_bigsad_with_a_bad_pacman_rom_frowns_instead_of_failing(self):
        self.with_mame()
        self.rom("pacman.zip")
        rc, out = self.run_game("yes", good="no")
        self.assertIn("rc=0", out)
        self.assertNotIn("DIE", out)
        self.assertIn("doesn't match this MAME", out)
        self.assertTrue(os.path.exists(os.path.join(self.ui, "nogame")))
        self.assertEqual(self.launched(), "")

    def test_normal_run_still_needs_the_rom(self):
        rc, out = self.run_game("no")
        self.assertIn("FIND_ROMS dkong", out)
        self.assertIn("DIE No dkong.zip found", out)
        self.assertFalse(os.path.exists(os.path.join(self.ui, "nogame")))

    def test_normal_run_plays_donkey_kong(self):
        self.with_mame()
        self.rom("dkong.zip")
        self.rom("pacman.zip")
        rc, out = self.run_game("no")
        self.assertIn("OK Donkey Kong is up", out)
        self.assertIn(" dkong -rompath ", self.launched())
        self.assertIn("DONKEYBOX_THEME=dkong", self.launched())

    def test_live_start_skips_the_rom_check_only_for_bigsad(self):
        src = open(DBX).read()
        self.assertIn('[[ $BIGSAD == yes || -f $ROMS/dkong.zip ]] || die "No $ROMS/dkong.zip.', src)
        self.assertIn('DONKEYBOX_BIGSAD="$BIGSAD"', src, "the window gets the switch")


UI = os.path.join(ROOT, "scripts", "lib", "ui.sh")
THEMED = f'''source '{UI}'; DASH_DIR=""
printf 'theme=%s\\n' "$(dbx_theme)"; girder 5 20 1; echo; girder_bounce 3 20 3; echo; elevator 1 A B C; banner "Hello"
'''


class Theme(unittest.TestCase):
    def run_ui(self, bigsad):
        with tempfile.TemporaryDirectory() as t:
            return bash(THEMED, env={"BIGSAD": bigsad, "LOG_FILE": os.path.join(t, "log")})

    def test_pacman_everywhere_with_bigsad(self):
        rc, out = self.run_ui("yes")
        self.assertEqual(rc, 0, out)
        self.assertIn("theme=pacman", out)
        self.assertIn("\U0001f47b", out, "a ghost chases")
        self.assertIn("\U0001f352", out, "a cherry at the end")
        self.assertIn("LEVEL 2 OF 3", out)
        self.assertIn("WAKA WAKA:", out)
        for dk in ("\U0001f98d", "BARRELS", "FLOOR"):
            self.assertNotIn(dk, out)

    def test_donkey_kong_by_default(self):
        rc, out = self.run_ui("no")
        self.assertEqual(rc, 0, out)
        self.assertIn("theme=dkong", out)
        self.assertIn("\U0001f98d", out)
        self.assertIn("BARRELS INCOMING:", out)
        self.assertIn("FLOOR 2 OF 3", out)
        self.assertNotIn("WAKA", out)

    def test_pac_meter_widths(self):
        # every state is as wide as Donkey Kong's girder: ghost + 20 columns + cherry (no colors without a terminal)
        for fill in (0, 7, 19, 20):
            for fn in ("pac_meter", "girder"):
                rc, out = bash(f"source '{UI}'; {fn} {fill} 20 1", env={"BIGSAD": "yes" if fn == "pac_meter" else "no"})
                self.assertEqual(len(out), 22, (fn, fill, out))
        for pos in (0, 10, 19):
            rc, out = bash(f"source '{UI}'; pac_bounce {pos} 20 {pos}", env={"BIGSAD": "yes"})
            self.assertEqual(len(out), 21, (pos, out))

    def test_dashboard_in_maze_colors(self):
        with tempfile.TemporaryDirectory() as t:
            script = f"source '{UI}'; python3() {{ :; }}; dash_start '{t}/dash' 1; kill $DASH_PID 2>/dev/null; cat '{t}/dash/index.html'"
            rc, out = bash(script, env={"BIGSAD": "yes", "LOG_FILE": os.path.join(t, "log")})
            self.assertIn("<h1>\u15e7 DonkeyBox", out)
            self.assertIn("#2121ff", out)
            self.assertNotIn("\U0001f98d", out)
            self.assertNotIn("@keyframes roll", out)

    def test_own_jingles(self):
        with tempfile.TemporaryDirectory() as t:
            for theme in ("pacman", "dkong"):
                r = subprocess.run(["python3", "-I", os.path.join(ROOT, "scripts", "lib", "chiptune.py"),
                                    os.path.join(t, theme), theme], capture_output=True, text=True)
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(sorted(os.listdir(os.path.join(t, theme))), ["done.wav", "fail.wav", "phase.wav"])
            with open(os.path.join(t, "pacman", "phase.wav"), "rb") as a, open(os.path.join(t, "dkong", "phase.wav"), "rb") as b:
                self.assertNotEqual(a.read(), b.read())

    def test_cabinet_artwork_and_plugin(self):
        import xml.dom.minidom
        lay = os.path.join(ROOT, "scripts", "mame", "artwork", "pacman", "default.lay")
        views = [v.getAttribute("name") for v in xml.dom.minidom.parse(lay).getElementsByTagName("view")]
        self.assertEqual(views, ["DonkeyBox Cabinet", "Game Only"], "same view names the plugin and -view look for")
        with open(os.path.join(ROOT, "scripts", "mame", "plugins", "donkeybox", "init.lua")) as f:
            lua = f.read()
        self.assertIn('os.getenv("DONKEYBOX_THEME") == "pacman"', lua)


def window_helpers():
    tree = ast.parse(open(WINDOW).read())
    keep = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in ("bigsad_on", "game_name", "placeholder_text")
            or isinstance(n, ast.Assign) and any(getattr(t, "id", "") in ("FROWN", "FROWN_CSS", "MAME_TITLE") for t in n.targets)]
    ns = {}
    exec(compile(ast.Module(body=keep, type_ignores=[]), WINDOW, "exec"), ns)
    methods = {n.name: n for c in tree.body if isinstance(c, ast.ClassDef) for n in c.body if isinstance(n, ast.FunctionDef)}
    return ns, methods


class Window(unittest.TestCase):
    ns, methods = window_helpers()

    def test_switch_from_env(self):
        on = self.ns["bigsad_on"]
        self.assertTrue(on({"DONKEYBOX_BIGSAD": "yes"}))
        self.assertFalse(on({"DONKEYBOX_BIGSAD": "no"}))
        self.assertFalse(on({}))

    def test_game_names_and_frown(self):
        text = self.ns["placeholder_text"]
        self.assertEqual(text(True), "Pac-Man is on its way...")
        self.assertEqual(text(False), "Donkey Kong is on its way...")
        self.assertEqual(text(True, frown=True), "\u2639\ufe0f")
        self.assertIn(b"#dbx-sad", self.ns["FROWN_CSS"])
        self.assertIn(b"font-size: 320px", self.ns["FROWN_CSS"])

    def test_finds_pacman_window(self):
        import re
        self.assertTrue(re.search(self.ns["MAME_TITLE"], "Pac-Man (Midway) [pacman] - MAME 0.264 (LP64)"))

    def test_game_not_pulled_in_once_frowning(self):
        first = self.methods["embed_game"].body[0]
        self.assertIsInstance(first, ast.If)
        self.assertIn('nogame', ast.unparse(first.test))
        self.assertEqual(ast.unparse(first.body[-1]), "return")

    def test_end_message_back_to_normal_size(self):
        self.assertIn("self.placeholder.set_name('dbx-wait')", ast.unparse(self.methods["on_child_exit"]))


if __name__ == "__main__":
    unittest.main(verbosity=2)
