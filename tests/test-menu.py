#!/usr/bin/env python3
"""Drives the live session's setup menu (scripts/lib/menu.sh) in a pseudo-terminal with real keystrokes, and checks
the settings it writes. No root, no network.   python3 -I tests/test-menu.py"""
import os, pty, select, subprocess, sys, tempfile, time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
UP, DOWN, SPACE, ENTER = b"\x1b[A", b"\x1b[B", b" ", b"\r"
fails = 0


def run(keys, extra="", tty=True):
    """Runs setup_menu OUT in bash, types `keys`, returns (exit code, settings written or None, screen text)."""
    d = tempfile.mkdtemp(); out = os.path.join(d, "menu.conf")
    script = (f'source "{REPO}/donkeybox.conf"; {extra}\n'
              f'source "{REPO}/scripts/lib/ui.sh"; source "{REPO}/scripts/lib/menu.sh"\n'
              f'LOG_FILE="{d}/log"; setup_menu "{out}"; echo "MENU-RC=$?"')
    env = dict(os.environ, TERM="xterm", LOG_FILE=os.path.join(d, "log"))
    if not tty:
        p = subprocess.run(["bash", "-c", script], stdin=subprocess.DEVNULL, capture_output=True, env=env, timeout=30)
        return p.returncode, (open(out).read() if os.path.exists(out) else None), p.stdout.decode()
    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe("bash", ["bash", "-c", script], env)
    screen = b""
    def drain(t=0.4):
        nonlocal screen
        end = time.time() + t
        while time.time() < end:
            r, _, _ = select.select([fd], [], [], 0.05)
            if r:
                try: screen += os.read(fd, 65536)
                except OSError: return
    drain(1.0)
    for k in keys:
        os.write(fd, k); drain(0.35)
    drain(1.5)
    _, status = os.waitpid(pid, 0)
    return os.waitstatus_to_exitcode(status), (open(out).read() if os.path.exists(out) else None), screen.decode("utf-8", "replace")


def conf(text):
    return dict(l.split("=", 1) for l in (text or "").splitlines() if "=" in l and not l.startswith("#"))


def check(name, ok):
    global fails
    print(("PASS " if ok else "FAIL ") + name)
    fails += not ok


rc, txt, scr = run([DOWN] * 6 + [ENTER])
c = conf(txt)
check("Enter on START with no changes keeps the conf's choices",
      rc == 0 and c.get("ENABLE_WINDOWS") == "yes" and c.get("ENABLE_MACOS") == "yes" and c.get("ENABLE_AI") == "yes")
check("models written as OLLAMA_MODELS", c.get("OLLAMA_MODELS", "").startswith('"gpt-oss:20b qwen3:30b'))
check("the girder stage is drawn", "START THE INSTALL" in scr and "D O N K E Y B O X" in scr)

rc, txt, _ = run([DOWN, SPACE, DOWN, DOWN, SPACE, DOWN, DOWN, DOWN, ENTER])   # macOS off, AI off, START
c = conf(txt)
check("Space flips macOS and AI off", rc == 0 and c.get("ENABLE_MACOS") == "no" and c.get("ENABLE_AI") == "no" and c.get("ENABLE_WINDOWS") == "yes")

rc, txt, _ = run([DOWN, DOWN, DOWN, DOWN, ENTER, DOWN, DOWN, ENTER])   # Enter flips too: AI models load-it-up -> medium
check("Enter on a choice flips it (AI models to medium)", rc == 0 and conf(txt).get("OLLAMA_MODELS") == '"gpt-oss:20b llama3.1:8b nomic-embed-text"')

rc, txt, _ = run([DOWN, DOWN, DOWN, SPACE, DOWN, SPACE, DOWN, DOWN, ENTER])   # AI off, then try to flip the locked models row
check("the AI models row is locked while AI is off", rc == 0 and conf(txt).get("ENABLE_AI") == "no"
      and conf(txt).get("OLLAMA_MODELS", "").startswith('"gpt-oss:20b qwen3:30b'))

rc, txt, _ = run([DOWN] * 6 + [SPACE, ENTER])
check("Space on START doesn't start, Enter does", rc == 0 and txt is not None)

rc, txt, scr = run([b"q"])
check("q cancels with nothing written", rc != 0 and txt is None and "cancelled" in scr)

rc, txt, _ = run([], extra="MENU=no")
check("MENU=no skips it", rc == 0 and txt is None)

rc, txt, _ = run([], tty=False)
check("no terminal skips it", rc == 0 and txt is None)

print("All passed" if not fails else f"{fails} failed")
sys.exit(1 if fails else 0)
