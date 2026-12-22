#!/usr/bin/env python3
"""Original 8-bit style jingles for DonkeyBox (square waves, no samples from anything).
chiptune.py OUTDIR [dkong|pacman]  -> writes phase.wav, done.wav, fail.wav
pacman is the bigsad switch's theme: chomps and sweeps of our own, not the game's tunes."""
import math, os, struct, sys, wave

RATE = 22050
def note(n):  # MIDI note -> Hz
    return 440.0 * 2 ** ((n - 69) / 12)

def render(seq, path, bpm=200, duty=0.25, vol=0.25):
    frames = bytearray()
    beat = 60.0 / bpm
    for n, beats in seq:
        count = int(RATE * beat * beats)
        for i in range(count):
            if n is None:
                v = 0.0
            else:
                ph = (i * note(n) / RATE) % 1.0
                env = min(1.0, (count - i) / (RATE * 0.02))  # tiny release, no clicks
                v = (vol if ph < duty else -vol) * env
            frames += struct.pack('<h', int(v * 32767))
    with wave.open(path, 'wb') as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(bytes(frames))


def sweep(parts, path, duty=0.5, vol=0.25):
    """parts: (start Hz, end Hz, seconds); start None = silence. The pitch glides within each part."""
    frames = bytearray()
    for f0, f1, secs in parts:
        count = int(RATE * secs)
        ph = 0.0
        for i in range(count):
            if f0 is None:
                v = 0.0
            else:
                ph = (ph + (f0 + (f1 - f0) * i / count) / RATE) % 1.0
                env = min(1.0, (count - i) / (RATE * 0.005))
                v = (vol if ph < duty else -vol) * env
            frames += struct.pack('<h', int(v * 32767))
    with wave.open(path, 'wb') as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(bytes(frames))


out = sys.argv[1]
theme = sys.argv[2] if len(sys.argv) > 2 else "dkong"
os.makedirs(out, exist_ok=True)
if theme == "pacman":
    # New level: two quick chomps, down-up, down-up
    sweep([(520, 260, .07), (260, 520, .07), (None, 0, .03), (520, 260, .07), (260, 520, .07)],
          os.path.join(out, 'phase.wav'))
    # All done: a bright little run up to a held top note
    render([(72, .25), (79, .25), (76, .25), (84, .5), (None, .25), (83, .25), (86, .25), (88, 1.5)],
           os.path.join(out, 'done.wav'), bpm=240, duty=0.5)
    # Failure: a slow wobble that sinks, then two soft blips
    sweep([(880 - 90 * k, 600 - 70 * k, .11) for k in range(7)] + [(None, 0, .08), (300, 300, .05), (None, 0, .06),
          (300, 300, .05)], os.path.join(out, 'fail.wav'), vol=0.22)
    sys.exit(0)
# New floor: a short climbing arpeggio
render([(60, .5), (64, .5), (67, .5), (72, 1)], os.path.join(out, 'phase.wav'))
# All done: a little victory fanfare
render([(67, .5), (67, .5), (67, .5), (72, 1.5), (None, .25), (71, .5), (72, 2)], os.path.join(out, 'done.wav'), duty=0.5)
# Failure: the sad slide down the girder
render([(67, 1), (66, 1), (65, 1), (64, 3)], os.path.join(out, 'fail.wav'), bpm=160)
