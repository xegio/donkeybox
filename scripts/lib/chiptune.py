#!/usr/bin/env python3
"""Original 8-bit style jingles for DonkeyBox (square waves, no samples from anything).
chiptune.py OUTDIR  -> writes phase.wav, done.wav, fail.wav"""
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

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
# New floor: a short climbing arpeggio
render([(60, .5), (64, .5), (67, .5), (72, 1)], os.path.join(out, 'phase.wav'))
# All done: a little victory fanfare
render([(67, .5), (67, .5), (67, .5), (72, 1.5), (None, .25), (71, .5), (72, 2)], os.path.join(out, 'done.wav'), duty=0.5)
# Failure: the sad slide down the girder
render([(67, 1), (66, 1), (65, 1), (64, 3)], os.path.join(out, 'fail.wav'), bpm=160)
