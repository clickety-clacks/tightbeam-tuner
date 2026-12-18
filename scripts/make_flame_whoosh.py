#!/usr/bin/env python3
"""Synthesizes the Vision Pro app's flame whoosh: the sound a chat window makes as it catches fire.

The sound is made here from seeded noise, so it is ours to ship and the same file comes out on
every run. Nothing is sampled or recorded.

    python3 scripts/make_flame_whoosh.py [output.wav]

It writes ios/TightbeamTunerVision/Sounds/FlameWhoosh.wav by default: one second of 48 kHz,
16-bit mono (spatial audio plays mono sources from a point in space).

The whoosh is a band of air noise that swells quickly as its pitch sweeps up, as a flame catches,
then falls away while it flickers, over a soft low thump where the fire takes hold.
"""

import math
import random
import struct
import sys
import wave
from pathlib import Path

RATE = 48_000
DURATION = 1.0
PEAK = 0.5  # -6 dBFS, leaving the level to the system's spatial mix.
SEED = 19

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUTPUT = ROOT / "ios" / "TightbeamTunerVision" / "Sounds" / "FlameWhoosh.wav"


def smoothstep(x):
    x = min(1.0, max(0.0, x))
    return x * x * (3 - 2 * x)


def envelope(t):
    """A quick swell to the peak at 0.2 s, then a tail that dies away by the end."""
    attack = 0.2
    if t < attack:
        return smoothstep(t / attack)
    tail = math.exp(-(t - attack) / 0.24)
    # Reaches exact silence at the end rather than stopping on a step.
    return tail * (1 - smoothstep((t - (DURATION - 0.12)) / 0.12))


def sweep(t):
    """The band's center in Hz: rising as the flame catches, settling as it burns."""
    if t < 0.22:
        return 260 + (1500 - 260) * smoothstep(t / 0.22)
    return 520 + (1500 - 520) * math.exp(-(t - 0.22) / 0.3)


def thump(t):
    """The low thump where the fire takes hold, gone within a third of a second."""
    rise = smoothstep(t / 0.06)
    return rise * math.exp(-max(0.0, t - 0.06) / 0.11)


def synthesize():
    rng = random.Random(SEED)
    count = int(RATE * DURATION)

    # Flicker: noise smoothed to a slow wobble, deepening as the flame burns.
    flicker = []
    level = 0.0
    target = 0.0
    for i in range(count):
        if i % (RATE // 11) == 0:
            target = rng.uniform(-1, 1)
        level += (target - level) * 0.0025
        flicker.append(level)

    low1 = low2 = 0.0
    band_low = band_band = 0.0
    hiss_last = 0.0
    samples = []
    for i in range(count):
        t = i / RATE
        noise = rng.uniform(-1, 1)

        # State-variable band-pass, swept: the rush of air.
        f = 2 * math.sin(math.pi * sweep(t) / RATE)
        q = 0.75
        band_low += f * band_band
        high = noise - band_low - q * band_band
        band_band += f * high
        air = band_band

        # Two one-pole low-passes: the thump.
        a = 1 - math.exp(-2 * math.pi * 140 / RATE)
        low1 += a * (noise - low1)
        low2 += a * (low1 - low2)
        body = low2 * 9.0 * thump(t)

        # A little high hiss on the crest, as a flame's edge.
        hiss = (noise - hiss_last) * 0.5
        hiss_last = noise
        hiss *= 0.05 * smoothstep((t - 0.12) / 0.08) * math.exp(-max(0.0, t - 0.2) / 0.15)

        wobble = 1 + 0.35 * smoothstep((t - 0.15) / 0.3) * flicker[i]
        samples.append((air * wobble + body + hiss) * envelope(t))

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
