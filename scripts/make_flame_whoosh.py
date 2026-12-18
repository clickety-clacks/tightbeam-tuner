#!/usr/bin/env python3
"""Synthesizes the Vision Pro app's flame whoosh: the sound a chat window makes as it catches fire.

The sound is made here from seeded noise, so it is ours to ship and the same file comes out on
every run. Nothing is sampled or recorded.

    python3 scripts/make_flame_whoosh.py [output.wav]

It writes ios/TightbeamTunerVision/Sounds/FlameWhoosh.wav by default: one second of 48 kHz,
16-bit mono (spatial audio plays mono sources from a point in space).

The sound is a gas grill lighting: a low, soft whump as the gas catches, a short rush of low air
as the flame spreads, and a quiet burning roar that dies away.
"""

import math
import random
import struct
import sys
import wave
from pathlib import Path

RATE = 48_000
DURATION = 1.0
PEAK = 0.2  # -14 dBFS: a quiet sound, under the system's spatial mix.
SEED = 19

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUTPUT = ROOT / "ios" / "TightbeamTunerVision" / "Sounds" / "FlameWhoosh.wav"


def smoothstep(x):
    x = min(1.0, max(0.0, x))
    return x * x * (3 - 2 * x)


def envelope(t):
    """A fast swell to the peak at 40 ms, then a tail that dies away by the end."""
    attack = 0.04
    if t < attack:
        return smoothstep(t / attack)
    tail = math.exp(-(t - attack) / 0.22)
    # Reaches exact silence at the end rather than stopping on a step.
    return tail * (1 - smoothstep((t - (DURATION - 0.15)) / 0.15))


def sweep(t):
    """The air band's center in Hz: low throughout, lifting a little as the flame spreads."""
    if t < 0.08:
        return 110 + (380 - 110) * smoothstep(t / 0.08)
    return 200 + (380 - 200) * math.exp(-(t - 0.08) / 0.2)


def whump(t):
    """The whump as the gas catches: a pressure pulse that is gone within a quarter second."""
    rise = smoothstep(t / 0.018)
    return rise * math.exp(-max(0.0, t - 0.018) / 0.09)


def synthesize():
    rng = random.Random(SEED)
    count = int(RATE * DURATION)

    # Flicker: noise smoothed to a slow wobble in the burning roar.
    flicker = []
    level = 0.0
    target = 0.0
    for i in range(count):
        if i % (RATE // 9) == 0:
            target = rng.uniform(-1, 1)
        level += (target - level) * 0.002
        flicker.append(level)

    low1 = low2 = 0.0
    roar1 = roar2 = 0.0
    band_low = band_band = 0.0
    phase = 0.0
    samples = []
    a_body = 1 - math.exp(-2 * math.pi * 120 / RATE)
    a_roar = 1 - math.exp(-2 * math.pi * 320 / RATE)
    for i in range(count):
        t = i / RATE
        noise = rng.uniform(-1, 1)

        # The whump: a low tone falling from 85 to 50 Hz under low-passed noise, both on the pulse.
        freq = 50 + 35 * math.exp(-t / 0.06)
        phase += 2 * math.pi * freq / RATE
        low1 += a_body * (noise - low1)
        low2 += a_body * (low1 - low2)
        body = (0.55 * math.sin(phase) + low2 * 10.0) * whump(t)

        # State-variable band-pass, swept low: the rush of air as the flame spreads.
        f = 2 * math.sin(math.pi * sweep(t) / RATE)
        q = 0.9
        band_low += f * band_band
        high = noise - band_low - q * band_band
        band_band += f * high
        air = band_band * 0.7 * smoothstep(t / 0.03)

        # The burning roar: low-passed noise that wobbles and fades.
        roar1 += a_roar * (noise - roar1)
        roar2 += a_roar * (roar1 - roar2)
        roar = roar2 * 3.0 * smoothstep((t - 0.05) / 0.1) * (1 + 0.4 * flicker[i])

        samples.append((body + air + roar) * envelope(t))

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
