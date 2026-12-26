#!/usr/bin/env python3
"""Draws DonkeyBox's start-up splash art (original art, no game sprites) into scripts/lib/splash-*.ans.

  python3 tools/make-splash.py          writes scripts/lib/splash-dkong.ans and scripts/lib/splash-pacman.ans
  python3 tools/make-splash.py --png    also writes rough previews to /tmp/splash-*.png (needs pillow; the real
                                        screenshots in docs/media/ come from the DonkeyBox window itself)

The .ans files are plain text with ANSI colour codes, ready for `cat`. The splash is wider than a normal terminal
(WIDTH columns), so DonkeyBox's window shrinks its font while it shows (see `splash` in scripts/lib/ui.sh).
The title lettering is figlet's "ANSI Shadow" style, drawn here from a small built-in alphabet.
"""
import os
import sys

WIDTH, HEIGHT = 132, 40
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# ANSI colours (256-colour palette; every terminal DonkeyBox uses has it)
C = dict(red="\033[38;5;196m", girder="\033[38;5;160m", rivet="\033[38;5;217m", cyan="\033[38;5;51m",
         yellow="\033[1;38;5;220m", orange="\033[38;5;208m", brown="\033[38;5;130m", wood="\033[38;5;172m",
         white="\033[1;97m", grey="\033[38;5;245m", blue="\033[38;5;27m", pink="\033[38;5;213m",
         ghost_r="\033[38;5;196m", ghost_c="\033[38;5;87m", ghost_o="\033[38;5;215m", dot="\033[38;5;223m",
         flame="\033[38;5;202m", reset="\033[0m")

# "ANSI Shadow" letters, 6 rows each
FONT = {
    "D": ["██████╗ ", "██╔══██╗", "██║  ██║", "██║  ██║", "██████╔╝", "╚═════╝ "],
    "O": [" ██████╗ ", "██╔═══██╗", "██║   ██║", "██║   ██║", "╚██████╔╝", " ╚═════╝ "],
    "N": ["███╗   ██╗", "████╗  ██║", "██╔██╗ ██║", "██║╚██╗██║", "██║ ╚████║", "╚═╝  ╚═══╝"],
    "K": ["██╗  ██╗", "██║ ██╔╝", "█████╔╝ ", "██╔═██╗ ", "██║  ██╗", "╚═╝  ╚═╝"],
    "E": ["███████╗", "██╔════╝", "█████╗  ", "██╔══╝  ", "███████╗", "╚══════╝"],
    "Y": ["██╗   ██╗", "╚██╗ ██╔╝", " ╚████╔╝ ", "  ╚██╔╝  ", "   ██║   ", "   ╚═╝   "],
    "B": ["██████╗ ", "██╔══██╗", "██████╔╝", "██╔══██╗", "██████╔╝", "╚═════╝ "],
    "X": ["██╗  ██╗", "╚██╗██╔╝", " ╚███╔╝ ", " ██╔██╗ ", "██╔╝ ██╗", "╚═╝  ╚═╝"],
    "I": ["██╗", "██║", "██║", "██║", "██║", "╚═╝"],
    "G": [" ██████╗ ", "██╔════╝ ", "██║  ███╗", "██║   ██║", "╚██████╔╝", " ╚═════╝ "],
    "S": ["███████╗", "██╔════╝", "███████╗", "╚════██║", "███████║", "╚══════╝"],
    "A": [" █████╗ ", "██╔══██╗", "███████║", "██╔══██║", "██║  ██║", "╚═╝  ╚═╝"],
    " ": ["   "] * 6,
}


class Canvas:
    def __init__(self, w=WIDTH, h=HEIGHT):
        self.w, self.h = w, h
        self.ch = [[" "] * w for _ in range(h)]
        self.col = [[""] * w for _ in range(h)]

    def put(self, x, y, text, color=""):
        for i, c in enumerate(text):
            if 0 <= x + i < self.w and 0 <= y < self.h and c != "\0":
                self.ch[y][x + i] = c
                self.col[y][x + i] = color

    def title(self, word, y, face, shade):
        rows = ["".join(FONT[c][r] for c in word) for r in range(6)]
        x = (self.w - len(rows[0])) // 2
        for r, line in enumerate(rows):
            for i, c in enumerate(line):
                if c != " ":
                    self.put(x + i, y + r, c, face if c == "█" else shade)

    def center(self, y, text, color):
        self.put((self.w - len(text)) // 2, y, text, color)

    def ansi(self):
        out = []
        for y in range(self.h):
            line, cur = [], None
            last = max([x for x in range(self.w) if self.ch[y][x] != " "], default=-1)
            for x in range(last + 1):
                c, k = self.ch[y][x], self.col[y][x]
                if c != " " and k != cur:
                    line.append(C["reset"] + C[k] if k else C["reset"]); cur = k
                line.append(c)
            out.append("".join(line) + C["reset"])
        return "\n".join(out).rstrip() + "\n"


def girder(cv, x0, x1, y_left, y_right):
    """A slanted steel girder from x0 to x1: a riveted top flange, a truss, a bottom flange; steps every few columns."""
    span = x1 - x0
    for x in range(x0, x1):
        y = y_left + round((y_right - y_left) * (x - x0) / span)
        cv.put(x, y, "▄", "girder")
        cv.put(x, y + 1, "╳" if (x - x0) % 4 == 1 else "═", "rivet" if (x - x0) % 4 == 1 else "girder")
        cv.put(x, y + 2, "▀", "girder")


def ladder(cv, x, y_top, y_bot):
    for y in range(y_top, y_bot + 1):
        cv.put(x, y, "╫─╫" if y % 2 else "║ ║", "cyan")


def barrel(cv, x, y, rolling=True):
    cv.put(x, y, "╭━━╮", "wood")
    cv.put(x, y + 1, "┃◎◎┃" if rolling else "┃══┃", "brown")
    cv.put(x, y + 2, "╰━━╯", "wood")


def chomper(cv, x, y):
    for r, row in enumerate(("▄███▄", "███▀ ", "▀███▀")): cv.put(x, y + r, row.replace(" ", "\0"), "yellow")


def ghost(cv, x, y, color):
    cv.put(x, y, "▄███▄", color); cv.put(x, y + 1, "█", color); cv.put(x + 1, y + 1, "▀", "white")
    cv.put(x + 2, y + 1, "█", color); cv.put(x + 3, y + 1, "▀", "white"); cv.put(x + 4, y + 1, "█", color)
    cv.put(x, y + 2, "█▀█▀█", color)


def dkong(version="0.5.0-alpha"):
    cv = Canvas()
    cv.title("DONKEYBOX", 1, "yellow", "orange")
    cv.center(8, "one stick  ·  rebuilds the whole laptop  ·  Ubuntu, Windows and macOS", "white")
    cv.center(9, f"version {version}", "grey")
    # the steel: four girders, alternating slope, ladders between, barrels on the way down
    G = [(4, 116, 12, 14), (16, 128, 21, 19), (4, 116, 26, 28), (4, 128, 35, 35)]
    for g in G: girder(cv, *g)

    def on(k, x):   # the row just above girder k at column x (where a barrel's bottom sits)
        x0, x1, yl, yr = G[k]
        return yl + round((yr - yl) * (x - x0) / (x1 - x0)) - 3

    ladder(cv, 98, 16, 19)
    ladder(cv, 30, 23, 26)
    ladder(cv, 108, 30, 34)
    ladder(cv, 60, 29, 34)
    # a stack of barrels top left (two on the girder, one on top), barrels rolling down
    barrel(cv, 6, on(0, 6), rolling=False); barrel(cv, 11, on(0, 11), rolling=False); barrel(cv, 8, on(0, 6) - 3, rolling=False)
    for k, x in ((0, 52), (1, 88), (2, 40), (3, 118)):
        barrel(cv, x, on(k, x))
        cv.put(x - 5 if k % 2 == 0 else x + 6, on(k, x) + 1, "∙ ∙", "grey")   # motion marks behind it
    # an oil drum with a flame, bottom left
    cv.put(8, 29, "  ) (  ", "flame"); cv.put(8, 30, " ( ) ) ", "flame")
    cv.put(8, 31, "╔═════╗", "blue"); cv.put(8, 32, "║ OIL ║", "blue"); cv.put(8, 33, "║     ║", "blue"); cv.put(8, 34, "╚═════╝", "blue")
    # the hero: a little runner on the bottom girder, and a heart waiting at the top
    cv.put(76, 32, " o ", "white"); cv.put(76, 33, "/█\\", "red"); cv.put(76, 34, "/ \\", "blue")
    cv.put(110, on(0, 110) + 1, "♥", "pink")
    cv.center(38, "BARRELS INCOMING  ·  HOW HIGH CAN YOU GET?", "red")
    return cv


def pacman(version="0.5.0-alpha"):
    cv = Canvas()
    cv.title("BIG SAD", 1, "yellow", "blue")
    cv.center(8, "DonkeyBox in Pac-Man mode  ·  one stick rebuilds the whole laptop", "white")
    cv.center(9, f"version {version}", "grey")
    # a maze: double-line walls, dots in the corridors, two power pellets
    top, bot, l, r = 11, 36, 4, 127
    cv.put(l, top, "╔" + "═" * (r - l - 1) + "╗", "blue")
    cv.put(l, bot, "╚" + "═" * (r - l - 1) + "╝", "blue")
    for y in range(top + 1, bot):
        cv.put(l, y, "║", "blue"); cv.put(r, y, "║", "blue")
    for (x0, x1, y) in [(14, 54, 16), (76, 118, 16), (14, 54, 31), (76, 118, 31)]:
        cv.put(x0, y - 1, "╔" + "═" * (x1 - x0 - 1) + "╗", "blue")
        cv.put(x0, y, "╚" + "═" * (x1 - x0 - 1) + "╝", "blue")
    # the ghost house in the middle (block-drawn sprites: every terminal font has these characters)
    cv.put(54, 21, "╔═════════  ═════════╗", "blue")
    for y in range(22, 26): cv.put(54, y, "║", "blue"); cv.put(75, y, "║", "blue")
    cv.put(54, 26, "╚════════════════════╝", "blue")
    for x, k in ((57, "ghost_c"), (63, "ghost_o"), (69, "pink")): ghost(cv, x, 22, k)
    for y in (13, 19, 28, 34):
        for x in range(8, 124, 4):
            if cv.ch[y][x] == " ": cv.put(x, y, "•", "dot")
    cv.put(8, 13, "●", "dot"); cv.put(123, 34, "●", "dot")
    # the chomper eating its way along the middle row (dots behind it are gone), a ghost after it
    for x in range(8, 60, 4): cv.put(x, 19, " ", "")
    chomper(cv, 60, 18); ghost(cv, 30, 18, "ghost_r")
    cv.center(38, "WAKA WAKA  ·  THE DONKEY TOOK THE DAY OFF", "yellow")
    return cv


def png(cv, path):
    from PIL import Image, ImageDraw, ImageFont
    rgb = dict(red=(255, 0, 0), girder=(215, 0, 0), rivet=(255, 175, 175), cyan=(0, 255, 255), yellow=(255, 215, 0),
               orange=(255, 135, 0), brown=(175, 95, 0), wood=(215, 135, 0), white=(255, 255, 255), grey=(138, 138, 138),
               blue=(0, 95, 255), pink=(255, 135, 255), ghost_r=(255, 0, 0), ghost_c=(95, 255, 255),
               ghost_o=(255, 175, 95), dot=(255, 215, 175), flame=(255, 95, 0))
    font = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", 16)
    cw, chh = 10, 19
    img = Image.new("RGB", (cv.w * cw + 20, cv.h * chh + 20), (8, 8, 15))
    d = ImageDraw.Draw(img)
    for y in range(cv.h):
        for x in range(cv.w):
            c = cv.ch[y][x]
            if c != " ":
                d.text((10 + x * cw, 10 + y * chh), c, font=font, fill=rgb.get(cv.col[y][x], (220, 220, 220)))
    img.save(path)


def main():
    version = open(os.path.join(ROOT, "VERSION")).read().strip()
    for name, make in (("dkong", dkong), ("pacman", pacman)):
        cv = make(version="@VERSION@")
        with open(os.path.join(ROOT, "scripts", "lib", f"splash-{name}.ans"), "w", encoding="utf-8") as f:
            f.write(cv.ansi())
        if "--png" in sys.argv:
            png(make(version=version), f"/tmp/splash-{name}.png")
    print("splash art written")


if __name__ == "__main__":
    main()
