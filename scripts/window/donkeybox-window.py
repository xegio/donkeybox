#!/usr/bin/python3
"""DonkeyBox all-in-one window: Donkey Kong, a real terminal and a web view in one window you never leave.

  donkeybox-window.py -- COMMAND...      (COMMAND runs in the built-in terminal, normally DonkeyBox itself)

Donkey Kong (MAME, started by DonkeyBox) is pulled into the main view. The terminal slides up only when DonkeyBox
needs you to type, and a web page swaps in when a step needs one (Windows ISO download). Either way the game pauses,
and it comes back by itself when that's done.  F1 game  F2 terminal  F3 web page.

DonkeyBox talks to this window through files in $DONKEYBOX_UI_DIR:
  state   "waiting" (needs you in the terminal) or "working"     (written by DonkeyBox)
  web     URL to show; removed when the page is no longer needed (written by DonkeyBox)
  pause   reason text while the game should be paused            (written here, read by the MAME plugin)
  active  exists while this window runs                          (written here)
  nogame  bigsad with no working Pac-Man: a big frown takes the game's place  (written by DonkeyBox)
  splash  "COLS ROWS" while the start-up art shows: the terminal grows tall and its font shrinks until that many
          columns and rows fit; both go back when the file is removed      (written by DonkeyBox)

bigsad (DONKEYBOX_BIGSAD=yes): Pac-Man instead of Donkey Kong, same window.
"""
import ctypes
import os
import re
import shutil
import subprocess
import sys

import gi

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
gi.require_version("Vte", "2.91")
gi.require_version("WebKit2", "4.1")
gi.require_version("GdkX11", "3.0")
from gi.repository import Gdk, GdkX11, GLib, Gtk, Pango, Vte, WebKit2  # noqa: E402

try:   # global hotkeys: F1-F3 work even while Donkey Kong holds the keyboard
    gi.require_version("Keybinder", "3.0")
    from gi.repository import Keybinder  # noqa: E402
except (ValueError, ImportError):
    Keybinder = None

UI = os.environ.get("DONKEYBOX_UI_DIR", "/tmp/donkeybox-ui")
DOWNLOADS = os.path.expanduser("~/Downloads")
DEBUG = bool(os.environ.get("DBX_DEBUG"))
HINT = "F1 game   F2 terminal   F3 web page   F4 let other windows on top"
# MAME names its window e.g. "Donkey Kong (US set 1) [dkong] - MAME 0.264 (LP64)", "Pac-Man (Midway) [pacman] - MAME ..."
MAME_TITLE = r"\[dkong\]|\[pacman\]|MAME"
TERM_HEIGHT = 320   # the terminal's normal height in pixels


def ui_file(name):
    return os.path.join(UI, name)


def bigsad_on(environ):
    """bigsad switch (donkeybox bigsad): Pac-Man instead of Donkey Kong."""
    return environ.get("DONKEYBOX_BIGSAD", "") in ("yes", "1")


def game_name(bigsad):
    return "Pac-Man" if bigsad else "Donkey Kong"


FROWN = "\u2639\ufe0f"   # frowning face emoji: bigsad, and no Pac-Man ROM that works
FROWN_CSS = b"#dbx-sad { color: #ffcc1a; font-size: 320px; }"


def placeholder_text(bigsad, frown=False):
    return FROWN if frown else f"{game_name(bigsad)} is on its way..."


def splash_scale(spec, cell_w, cell_h, avail_w, avail_h):
    """Font scale that fits a "COLS ROWS" splash into avail_w x avail_h pixels, given the cell size at scale 1.
    Never larger than 1 (the art is only ever shrunk), never below 0.3 (unreadable); None for a bad spec."""
    try:
        cols, rows = (int(v) for v in spec.split()[:2])
    except ValueError:
        return None
    if cols <= 0 or rows <= 0 or cell_w <= 0 or cell_h <= 0:
        return None
    return max(0.3, min(1.0, avail_w / (cols * cell_w), avail_h / (rows * cell_h)))


def read(name):
    try:
        with open(ui_file(name)) as f:
            return f.read().strip()
    except OSError:
        return ""


class DonkeyBoxWindow(Gtk.Window):
    def __init__(self, argv):
        super().__init__(title="DonkeyBox")
        # Fill the screen without "maximize": GNOME ignores keep-above for maximized windows.
        geo = self.workarea()
        self.set_default_size(geo.width, geo.height)
        self.move(geo.x, geo.y)
        self.connect("delete-event", self.on_close)
        self.connect("key-press-event", self.on_key)
        os.makedirs(UI, exist_ok=True)
        open(ui_file("active"), "w").close()

        # Main area: a stack that slides between the game and the web page.
        self.stack = Gtk.Stack(transition_type=Gtk.StackTransitionType.SLIDE_LEFT_RIGHT, transition_duration=350)
        self.game = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        self.bigsad = bigsad_on(os.environ)
        self.frown = False      # bigsad without a working Pac-Man: DonkeyBox writes ui/nogame
        self.placeholder = Gtk.Label(label=placeholder_text(self.bigsad))
        self.placeholder.set_justify(Gtk.Justification.CENTER)
        self.placeholder.set_line_wrap(True)
        # Without the game this area is one big empty page: dark, with readable text, like the game's own.
        css = Gtk.CssProvider()
        css.load_from_data(b"#dbx-game { background-color: #08080f; } #dbx-wait { color: #ffcc1a; font-size: 24px; } "
                           + FROWN_CSS)
        self.game.set_name("dbx-game")
        self.placeholder.set_name("dbx-wait")
        for w in (self.game, self.placeholder):
            w.get_style_context().add_provider(css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        self.game.pack_start(self.placeholder, True, True, 0)
        self.socket = None      # the area Donkey Kong's own window is put into
        self.game_xid = None
        self.moving_xid = None  # MAME's window while it is being moved in
        self.on_top = True
        self._x = self._xd = None   # Xlib, for x_parent
        self.reembeds = 0
        self.vm_hands = False   # a VM window has the person's hands: we stay out of the way
        self.stack.add_named(self.game, "game")

        self.web = WebKit2.WebView()
        WebKit2.WebContext.get_default().connect("download-started", self.on_download)
        web_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        bar = Gtk.Box(spacing=6)
        self.web_label = Gtk.Label(xalign=0)
        back = Gtk.Button(label="Back to the game (F1)")
        back.connect("clicked", lambda *_: self.show_game(user=True))
        bar.pack_start(self.web_label, True, True, 6)
        bar.pack_end(back, False, False, 6)
        web_box.pack_start(bar, False, False, 4)
        web_box.pack_start(self.web, True, True, 0)
        self.stack.add_named(web_box, "web")

        # The terminal slides up from the bottom.
        self.term = Vte.Terminal()
        self.term.set_scrollback_lines(20000)
        self.term.set_font(Pango.FontDescription("DejaVu Sans Mono 11"))
        self.term.connect("child-exited", self.on_child_exit)
        scroll = Gtk.ScrolledWindow()
        scroll.add(self.term)
        scroll.set_size_request(-1, TERM_HEIGHT)
        self.term_scroll = scroll
        self.splash = ""
        self.term_rev = Gtk.Revealer(transition_type=Gtk.RevealerTransitionType.SLIDE_UP, transition_duration=300)
        self.term_rev.add(scroll)

        self.status = Gtk.Label(label=HINT, xalign=0)
        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        root.pack_start(self.stack, True, True, 0)
        root.pack_start(self.term_rev, False, False, 0)
        root.pack_start(self.status, False, False, 2)
        self.add(root)

        self.web_url = ""
        self.state = ""
        self.term_pinned = False   # opened by hand (F2): stays until closed by hand
        self.child_done = False
        self.term_rev.set_reveal_child(True)   # at start: until Donkey Kong is up (and for a sudo password)
        env = [f"{k}={v}" for k, v in os.environ.items()] + [f"DONKEYBOX_UI_DIR={UI}"]
        self.term.spawn_async(Vte.PtyFlags.DEFAULT, os.getcwd(), argv, env, GLib.SpawnFlags.SEARCH_PATH,
                              None, None, -1, None, None)
        GLib.timeout_add(500, self.poll)
        # Stay in front of everything (installer, welcome screen, update pop-ups, VM windows). F4 toggles.
        self.set_keep_above(True)
        # A VM's window (QEMU) grabs the keyboard when it opens, even behind us: take it straight back,
        # or the game's keys would land in Windows setup.
        self.connect("notify::is-active", self.on_active_changed)
        self.term_rev.connect("notify::child-revealed", lambda *_: GLib.timeout_add(50, self.refit_later))
        if Keybinder is not None:
            Keybinder.init()
            for key, fn in (("F1", self.hot_f1), ("F2", self.hot_f2), ("F3", self.hot_f3), ("F4", self.hot_f4)):
                if not Keybinder.bind(key, fn) and DEBUG:
                    print("could not grab", key, file=sys.stderr)

    # ---- the game ----
    def find_mame(self):
        if not shutil.which("xdotool"):
            if DEBUG:
                print("no xdotool on PATH", file=sys.stderr)
            return None
        try:
            out = subprocess.run(["xdotool", "search", "--onlyvisible", "--name", MAME_TITLE], capture_output=True,
                                 text=True, timeout=2).stdout.split()
            pids = set(subprocess.run(["pgrep", "-x", "mame"], capture_output=True, text=True, timeout=2).stdout.split())
        except (OSError, subprocess.SubprocessError):
            return None
        # Only MAME's own window: a terminal whose title mentions MAME (a command typed in it) matches the name too,
        # and pulling that in instead left the game floating on top of the window (practice run 28).
        for xid in reversed(out):
            pid = self.xdo("getwindowpid", xid).strip()
            if pid in pids or (not pid and re.search(r"\[dkong\].* - MAME", self.xdo("getwindowname", xid))):
                return int(xid)
        return None

    def x_parent(self, xid):
        """The X window that holds xid, or None if it can't be asked (Xlib straight, no extra package)."""
        try:
            if self._x is None:
                self._x = ctypes.cdll.LoadLibrary("libX11.so.6")
                self._x.XOpenDisplay.restype = ctypes.c_void_p
                self._x.XQueryTree.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(ctypes.c_ulong),
                                               ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_void_p),
                                               ctypes.POINTER(ctypes.c_uint)]
                self._x.XFree.argtypes = [ctypes.c_void_p]
                self._xd = self._x.XOpenDisplay(None)
            if not self._xd:
                return None
            root, parent, kids, n = ctypes.c_ulong(), ctypes.c_ulong(), ctypes.c_void_p(), ctypes.c_uint()
            if not self._x.XQueryTree(self._xd, xid, ctypes.byref(root), ctypes.byref(parent), ctypes.byref(kids), ctypes.byref(n)):
                return None
            if kids.value:
                self._x.XFree(kids)
            return parent.value
        except (OSError, AttributeError):
            return None

    def embed_game(self):
        # Pulling another program's window in only works on X11 (GDK_BACKEND=x11; XWayland is fine).
        if self.frown or os.path.exists(ui_file("nogame")):   # bigsad, no game to pull in: the frown stays
            self.show_frown()
            return
        if not isinstance(Gdk.Display.get_default(), GdkX11.X11Display):
            return
        if self.game_xid and not self.xdo("getwindowname", str(self.game_xid)):
            self.on_game_gone()   # MAME closed (e.g. before a reboot)
        elif self.game_xid and self.socket is not None and self.socket.get_window() is not None:
            # Taken back out by the window manager (it floated on top in practice run 28): pull it in again.
            p = self.x_parent(self.game_xid)
            if p is not None and p != self.socket.get_window().get_xid() and self.reembeds < 5:
                self.reembeds += 1   # at most 5 times: a window manager that keeps it out wins (no endless flicker)
                if DEBUG:
                    print("game window left us (parent", hex(p), "): pulling it in again", file=sys.stderr)
                xid, self.game_xid = self.game_xid, None
                self.moving_xid = xid
                self.xdo("windowunmap", str(xid))
                GLib.timeout_add(1000, self.finish_embed, xid, self.socket.get_window().get_xid())
                return
        if self.game_xid or self.moving_xid:
            return
        xid = self.find_mame()
        if not xid:
            return
        if self.socket is None:
            self.socket = Gtk.DrawingArea()
            self.socket.set_can_focus(True)
            self.socket.connect("size-allocate", self.fit_game)
            self.game.remove(self.placeholder)
            self.game.pack_start(self.socket, True, True, 0)
            self.socket.show()
        win = self.socket.get_window()
        if win is None or not self.socket.get_mapped():
            return   # not on screen yet: next round
        win.ensure_native()
        Gdk.Display.get_default().flush()   # the X server must know our window before MAME's can move in
        # A mapped top-level window doesn't move cleanly: hide it, give the window manager a second to let go,
        # move it in, show it again (what worked by hand in the 2026-12-10 test).
        self.moving_xid = xid
        self.xdo("windowunmap", str(xid))
        GLib.timeout_add(1000, self.finish_embed, xid, win.get_xid())

    def show_frown(self):
        if self.frown or self.socket is not None:
            return
        self.frown = True
        self.placeholder.set_text(FROWN)
        self.placeholder.set_name("dbx-sad")
        if self.stack.get_visible_child_name() == "game" and self.state != "waiting":
            self.term_rev.set_reveal_child(True)   # no cabinet side panel shows the progress: the terminal stays up

    def finish_embed(self, xid, parent):
        self.moving_xid = None
        if self.socket is None or not self.xdo_ok("windowreparent", str(xid), str(parent)):
            self.xdo("windowmap", str(xid))   # don't leave the game hidden; try again next round
            return False
        self.game_xid = xid
        self.xdo("windowmove", str(xid), "0", "0")
        self.fit_game()
        self.xdo("windowmap", str(xid))
        if self.state == "waiting":
            # A question is open: the keyboard stays in the terminal. The game took it, and the answers were typed
            # into Donkey Kong instead (practice run 29: the user name question came just as the game came in).
            self.show_terminal()
            return False
        if not self.term_pinned:
            self.term_rev.set_reveal_child(False)
        self.focus_game()
        return False

    def xdo(self, *args):
        try:
            r = subprocess.run(["xdotool", *args], capture_output=True, text=True, timeout=2)
            if DEBUG:
                print("xdotool", *args, "->", r.returncode, r.stdout.strip()[:60], r.stderr.strip()[:80], file=sys.stderr)
            return r.stdout.strip() if r.returncode == 0 else ""
        except (OSError, subprocess.SubprocessError):
            return ""

    def xdo_ok(self, *args):
        try:
            return subprocess.run(["xdotool", *args], capture_output=True, timeout=2).returncode == 0
        except (OSError, subprocess.SubprocessError):
            return False

    def fit_game(self, *_):
        if self.game_xid and self.socket is not None:
            a = self.socket.get_allocation()
            self.xdo("windowsize", str(self.game_xid), str(max(a.width, 64)), str(max(a.height, 64)))

    def workarea(self):
        d = Gdk.Display.get_default()
        mon = d.get_primary_monitor() or d.get_monitor(0)
        return mon.get_workarea()

    def focus_game(self):
        # Our own window has to hold the focus first (e.g. coming back from the web page), then hand it to the game.
        if self.game_xid:
            self.take_keyboard()
            GLib.timeout_add(150, self.focus_game_now)

    def focus_game_now(self):
        if self.game_xid and self.stack.get_visible_child_name() == "game":
            self.xdo("windowfocus", "--sync", str(self.game_xid))
        return False

    def on_game_gone(self, *_):
        self.game_xid = None
        if self.socket is not None:
            self.game.remove(self.socket)
            self.socket = None
        if not self.child_done:
            self.placeholder.set_text(f"{game_name(self.bigsad)} is taking a break. DonkeyBox is still working: see the terminal below.")
            self.term_rev.set_reveal_child(True)   # the game's side panel is gone, so progress shows here
        self.game.pack_start(self.placeholder, True, True, 0)
        self.placeholder.show()

    def pause(self, why):
        with open(ui_file("pause"), "w") as f:
            f.write(why + "\n")

    def resume(self):
        try:
            os.remove(ui_file("pause"))
        except OSError:
            pass

    # ---- the start-up splash ----
    def set_splash(self, spec):
        """Make room for the big start-up art: a tall terminal with a small font. An empty spec puts both back."""
        if spec:
            alloc = self.get_allocation()
            avail_h = max(TERM_HEIGHT, alloc.height - self.status.get_allocated_height() - 8)
            scale = self.term.get_font_scale() or 1.0
            want = splash_scale(spec, self.term.get_char_width() / scale, self.term.get_char_height() / scale,
                                alloc.width - 4, avail_h - 4)
            if want is None:
                return
            self.term_scroll.set_size_request(-1, avail_h)
            self.term_rev.set_reveal_child(True)
            self.term.set_font_scale(want)
        else:
            self.term.set_font_scale(1.0)
            self.term_scroll.set_size_request(-1, TERM_HEIGHT)
        self.refit_later()

    # ---- switching views ----
    def show_game(self, user=False):
        self.stack.set_visible_child_name("game")
        if user:
            self.term_pinned = False
        if self.state != "waiting" or user:
            # bigsad frown: no cabinet side panel shows the progress, so the terminal stays up under it
            self.term_rev.set_reveal_child(self.child_done or self.frown)
            self.resume()
        self.focus_game()

    def take_keyboard(self):
        # The game's window holds the X keyboard focus while you play: take it back for the terminal/page.
        w = self.get_window()
        if w is not None:
            w.focus(Gdk.CURRENT_TIME)

    def show_terminal(self, pinned=False):
        self.term_pinned = self.term_pinned or pinned
        self.term_rev.set_reveal_child(True)
        self.take_keyboard()
        self.term.grab_focus()
        self.pause("ANSWER IN THE TERMINAL")

    def show_web(self):
        if not self.web_url:
            return
        self.stack.set_visible_child_name("web")
        self.take_keyboard()
        self.web.grab_focus()
        self.pause("SEE THE PAGE")

    def hot_f1(self, *_):
        self.present_self()
        self.show_game(user=True)

    def hot_f2(self, *_):
        self.present_self()
        if self.term_rev.get_reveal_child() and self.state != "waiting":
            self.term_pinned = False
            self.show_game(user=True)
        else:
            self.show_terminal(pinned=True)

    def hot_f3(self, *_):
        self.present_self()
        self.show_web()

    def hot_f4(self, *_):
        self.on_top = not self.on_top
        self.set_keep_above(self.on_top)
        if self.on_top:
            self.present_self()
        self.status.set_text(("DonkeyBox stays on top" if self.on_top else "Other windows may cover DonkeyBox now")
                             + "   " + HINT)

    def on_active_changed(self, *_):
        if not self.is_active() and self.on_top and not self.child_done:
            GLib.timeout_add(400, self.reclaim_focus)

    def reclaim_focus(self):
        if self.is_active() or not self.on_top or self.child_done:
            return False
        if any(w.get_visible() and w is not self and w.get_transient_for() is self for w in Gtk.Window.list_toplevels()):
            return False   # our own dialog has it
        self.present_self()
        if self.stack.get_visible_child_name() == "game" and not self.term_rev.get_reveal_child():
            self.focus_game()
        elif self.term_rev.get_reveal_child():
            self.take_keyboard(); self.term.grab_focus()
        return False

    def refit_later(self):
        # The terminal's slide changes the game area: fit MAME again once the slide has settled.
        self.fit_game()
        GLib.timeout_add(350, lambda: (self.fit_game(), False)[1])
        return False

    def present_self(self):
        if self.on_top:
            self.present()

    def on_key(self, _w, ev):
        if Keybinder is not None:
            return False   # the global hotkeys already handle F1-F4
        fn = {Gdk.KEY_F1: self.hot_f1, Gdk.KEY_F2: self.hot_f2, Gdk.KEY_F3: self.hot_f3, Gdk.KEY_F4: self.hot_f4}
        if ev.keyval not in fn:
            return False
        fn[ev.keyval]()
        return True

    # ---- DonkeyBox's requests ----
    def poll(self):
        self.embed_game()
        sp = read("splash")
        if sp != self.splash:
            self.splash = sp
            self.set_splash(sp)
        state, url = read("state"), read("web")
        if state != self.state:
            self.state = state
            # "vmhands": a VM window needs the person's hands (the macOS install). Run 24: keep-above covered
            # it and took the keyboard back. Step aside until the step ends, then come back on top.
            if state == "vmhands" and not self.vm_hands:
                self.vm_hands, self.on_top = True, False
                self.set_keep_above(False)
                self.iconify()
                self.status.set_text("The VM window is yours now: DonkeyBox comes back when it closes.   " + HINT)
                return True
            if state != "vmhands" and self.vm_hands:
                self.vm_hands, self.on_top = False, True
                self.set_keep_above(True)
                self.deiconify()
                self.present_self()
            if state == "waiting":
                self.show_terminal()
            elif self.stack.get_visible_child_name() == "game" and not self.term_pinned:
                self.show_game()
            elif self.term_pinned and self.stack.get_visible_child_name() == "game":
                # Run 28: with the terminal pinned (F2) the game kept "ANSWER IN THE TERMINAL" after the answer.
                self.pause("NO QUESTION - F1 PLAYS")
        if url != self.web_url:
            self.web_url = url
            if url:
                self.web_label.set_text(f"DonkeyBox needs this page. {game_name(self.bigsad)} waits (F1 brings it back).   {url}")
                self.web.load_uri(url)
                self.show_web()
            elif self.stack.get_visible_child_name() == "web":
                self.show_game()   # the page's job is done: back to the game by itself
        return True

    def on_download(self, _ctx, download):
        download.connect("decide-destination", self.on_destination)
        download.connect("finished", self.on_downloaded)
        self.status.set_text("Downloading... (the page can stay open; F1 plays meanwhile)   " + HINT)

    def on_destination(self, download, name):
        os.makedirs(DOWNLOADS, exist_ok=True)
        final = os.path.join(DOWNLOADS, os.path.basename(name or "download"))
        download.donkeybox_final = final
        download.set_destination("file://" + final + ".part")   # renamed when complete: DonkeyBox never sees half a file
        return True

    def on_downloaded(self, download):
        final = getattr(download, "donkeybox_final", None)
        if final and os.path.exists(final + ".part"):
            os.replace(final + ".part", final)
        self.status.set_text(f"Downloaded {os.path.basename(final or '')}   " + HINT)

    def on_child_exit(self, _t, status):
        self.child_done = True
        if self.vm_hands:   # stopped while stepped aside for a VM window: come back so the result is seen
            self.vm_hands, self.on_top = False, True
            self.set_keep_above(True)
            self.deiconify()
            self.present()
        self.resume()
        self.term_rev.set_reveal_child(True)
        self.placeholder.set_name("dbx-wait")   # the end message in normal-size text, also after the bigsad frown
        code = status >> 8 if status > 255 else status
        if code == 0:
            self.placeholder.set_text("DonkeyBox is finished.\nClose this window and enjoy the best laptop ever.")
            self.status.set_text("DonkeyBox is finished. Close this window when you're done.")
        else:
            self.placeholder.set_text("DonkeyBox stopped before the end.\nThe terminal below says why.")
            self.status.set_text(f"DonkeyBox stopped (exit {code}). Close this window when you're done.")

    def on_close(self, *_):
        if not self.child_done:
            d = Gtk.MessageDialog(transient_for=self, modal=True, message_type=Gtk.MessageType.WARNING,
                                  buttons=Gtk.ButtonsType.YES_NO, text="DonkeyBox is still working.")
            d.format_secondary_text("Closing the window stops it. It picks up where it stopped when you run it again. Close anyway?")
            ok = d.run() == Gtk.ResponseType.YES
            d.destroy()
            if not ok:
                return True
        for n in ("active", "pause"):
            try:
                os.remove(ui_file(n))
            except OSError:
                pass
        Gtk.main_quit()
        return False


def main():
    argv = sys.argv[1:]
    if argv and argv[0] == "--":
        argv = argv[1:]
    if not argv:
        argv = [os.environ.get("SHELL", "/bin/bash")]
    w = DonkeyBoxWindow(argv)
    w.show_all()
    Gtk.main()


if __name__ == "__main__":
    main()
