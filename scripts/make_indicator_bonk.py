#!/usr/bin/env python3
"""Synthesizes the Vision Pro app's indicator bonk: the sound an off-screen indicator makes when
it is tapped, a short, flat, low holographic button press.

The sound is made here from plain tones, so it is ours to ship and the same file comes out on
every run. Nothing is sampled or recorded.

    python3 scripts/make_indicator_bonk.py [output.wav]

It writes ios/TightbeamTunerVision/Sounds/IndicatorBonk.wav by default: 0.25 s of 48 kHz,
16-bit mono (spatial audio plays mono sources from a point in space).

The bonk is a low tone that drops a little in pitch as it fades, with a soft hollow overtone
for the holographic edge, a click-free start and a quick, flat decay.
"""

import math
import struct
import sys
import wave
from pathlib import Path

RATE = 48_000
DURATION = 0.25
PEAK = 0.2  # -14 dBFS, as quiet as the flame whump.

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUTPUT = ROOT / "ios" / "TightbeamTunerVision" / "Sounds" / "IndicatorBonk.wav"


def envelope(t):
    """A 4 ms rise, then a quick decay that is silent by the end."""
    attack = 0.004
    if t < attack:
        return t / attack
    fade = max(0.0, 1 - (t - (DURATION - 0.04)) / 0.04) if t > DURATION - 0.04 else 1.0
    return math.exp(-(t - attack) / 0.055) * fade


def synthesize():
    count = int(RATE * DURATION)
    phase = 0.0
    samples = []
    for i in range(count):
        t = i / RATE
        # The fundamental falls from 190 Hz to 150 Hz over the first 60 ms.
        freq = 150 + 40 * math.exp(-t / 0.03)
        phase += 2 * math.pi * freq / RATE
        tone = math.sin(phase)
        # Odd harmonics, softly, for a hollow, synthetic edge that keeps the register low.
        hollow = 0.22 * math.sin(3 * phase) + 0.08 * math.sin(5 * phase) * math.exp(-t / 0.02)
        samples.append((tone + hollow) * envelope(t))
    peak = max(abs(s) for s in samples)
    return [s * PEAK / peak for s in samples]


def write(path, samples):
    path.parent.mkdir(parents=True, exist_ok=True)
    frames = b"".join(struct.pack("<h", max(-32767, min(32767, round(s * 32767)))) for s in samples)
    with wave.open(str(path), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(frames)


if __name__ == "__main__":
    output = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_OUTPUT
    write(output, synthesize())
    print(output)
