#!/usr/bin/env python3
"""Generate the ZigTempest sound effects as 16-bit PCM mono WAV files.

Retro synth effects in the spirit of the 1981 Atari arcade: chunky, noisy,
low bit-depth feel. Run from the project root:  python3 tools/gen_wav.py
Writes every clip into resources/.
"""
import math
import os
import random
import struct
import wave

SR = 44100  # sample rate
OUT = os.path.join(os.path.dirname(__file__), "..", "resources")


def write_wav(name, samples):
    os.makedirs(OUT, exist_ok=True)
    path = os.path.join(OUT, name)
    with wave.open(path, "w") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        frames = bytearray()
        for s in samples:
            v = int(max(-1.0, min(1.0, s)) * 32767)
            frames += struct.pack("<h", v)
        w.writeframes(bytes(frames))
    print(f"wrote {name} ({len(samples)} samples)")


def t(i):
    return i / SR


def env_ad(i, n, a=0.01, d=0.5):
    """Attack/decay envelope over n samples."""
    x = i / n
    if x < a:
        return x / a
    return max(0.0, 1.0 - (x - a) / (1.0 - a)) ** d


def square(phase):
    return 1.0 if (phase % 1.0) < 0.5 else -1.0


def saw(phase):
    return 2.0 * (phase % 1.0) - 1.0


def noise():
    return random.uniform(-1.0, 1.0)


# ── player_shot: short descending "pew" ─────────────────────────────
def player_shot():
    n = int(0.13 * SR)
    out = []
    for i in range(n):
        f = 900 * math.exp(-t(i) * 14)  # pitch drops fast
        ph = 900 * (1 - math.exp(-t(i) * 14)) / 14  # integrated phase
        out.append(square(ph) * env_ad(i, n, 0.02, 1.2) * 0.5)
    return out


# ── enemy_shot: ascending blip ───────────────────────────────────────
def enemy_shot():
    n = int(0.12 * SR)
    out = []
    for i in range(n):
        ph = 400 + 700 * t(i)
        out.append(square(ph) * env_ad(i, n, 0.02, 1.0) * 0.35)
    return out


# ── enemy_death: small noise pop ─────────────────────────────────────
def enemy_death():
    n = int(0.16 * SR)
    out = []
    for i in range(n):
        e = env_ad(i, n, 0.01, 2.0)
        out.append(noise() * e * 0.5 + square(180 * t(i)) * e * 0.2)
    return out


# ── claw_death: descending explosion ────────────────────────────────
def claw_death():
    n = int(0.6 * SR)
    out = []
    lp = 0.0
    for i in range(n):
        e = env_ad(i, n, 0.01, 1.4)
        # sweeping lowpass on noise + descending tone
        cutoff = 0.4 * math.exp(-t(i) * 3) + 0.02
        lp += cutoff * (noise() - lp)
        f = 300 * math.exp(-t(i) * 4)
        out.append((lp * 0.7 + square(f) * 0.3) * e * 0.7)
    return out


# ── superzapper: electric crackle/buzz ───────────────────────────────
def _crackle(dur, gain):
    n = int(dur * SR)
    out = []
    for i in range(n):
        e = env_ad(i, n, 0.005, 1.0)
        buzz = square(120 + 40 * math.sin(2 * math.pi * 30 * t(i)))
        crack = noise() * (1.0 if random.random() < 0.3 else 0.0)
        out.append((buzz * 0.4 + crack * 0.6) * e * gain)
    return out


def superzapper():
    return _crackle(0.45, 0.7)


def superzapper_half():
    return _crackle(0.25, 0.45)


# ── flipper_flip: short blip ─────────────────────────────────────────
def flipper_flip():
    n = int(0.08 * SR)
    out = []
    for i in range(n):
        out.append(square(650) * env_ad(i, n, 0.02, 1.0) * 0.3)
    return out


# ── spiker: low buzz with tremolo ────────────────────────────────────
def spiker():
    n = int(0.3 * SR)
    out = []
    for i in range(n):
        trem = 0.5 + 0.5 * math.sin(2 * math.pi * 24 * t(i))
        out.append(saw(110) * trem * env_ad(i, n, 0.02, 1.0) * 0.35)
    return out


# ── fuseball: zing (fast rising sweep) ───────────────────────────────
def fuseball():
    n = int(0.16 * SR)
    out = []
    for i in range(n):
        ph = 1200 * math.exp(t(i) * 6)
        out.append(square(ph) * env_ad(i, n, 0.01, 1.0) * 0.35)
    return out


# ── pulsar_charge: rising sweep ──────────────────────────────────────
def pulsar_charge():
    n = int(0.5 * SR)
    out = []
    for i in range(n):
        ph = 200 * math.exp(t(i) * 3.6)
        out.append(saw(ph) * env_ad(i, n, 0.05, 0.8) * 0.35)
    return out


# ── pulsar_zap: sharp zap ────────────────────────────────────────────
def pulsar_zap():
    n = int(0.22 * SR)
    out = []
    for i in range(n):
        e = env_ad(i, n, 0.005, 1.5)
        out.append((noise() * 0.5 + square(1500 * math.exp(-t(i) * 8)) * 0.5) * e * 0.6)
    return out


# ── warp: rising whoosh ──────────────────────────────────────────────
def warp():
    n = int(1.6 * SR)
    out = []
    lp = 0.0
    for i in range(n):
        x = i / n
        e = math.sin(math.pi * x)  # rise then fall
        cutoff = 0.02 + 0.5 * x * x
        lp += cutoff * (noise() - lp)
        f = 80 + 400 * x * x
        out.append((lp * 0.6 + saw(f) * 0.25 * x) * e * 0.6)
    return out


# ── level_clear: ascending jingle ────────────────────────────────────
def level_clear():
    notes = [523, 659, 784, 1047]  # C5 E5 G5 C6
    out = []
    per = int(0.16 * SR)
    for f in notes:
        for i in range(per):
            out.append(square(f) * env_ad(i, per, 0.02, 0.9) * 0.35)
    return out


# ── extra_life: two-note chime ───────────────────────────────────────
def extra_life():
    out = []
    for f, dur in ((880, 0.18), (1318, 0.3)):
        n = int(dur * SR)
        for i in range(n):
            out.append(math.sin(2 * math.pi * f * t(i)) * env_ad(i, n, 0.01, 1.2) * 0.4)
    return out


# ── spin: soft tick per lane step ────────────────────────────────────
def spin():
    n = int(0.03 * SR)
    out = []
    for i in range(n):
        out.append(noise() * env_ad(i, n, 0.01, 2.0) * 0.15)
    return out


def main():
    random.seed(1981)
    write_wav("player_shot.wav", player_shot())
    write_wav("enemy_shot.wav", enemy_shot())
    write_wav("enemy_death.wav", enemy_death())
    write_wav("claw_death.wav", claw_death())
    write_wav("superzapper.wav", superzapper())
    write_wav("superzapper_half.wav", superzapper_half())
    write_wav("flipper_flip.wav", flipper_flip())
    write_wav("spiker.wav", spiker())
    write_wav("fuseball.wav", fuseball())
    write_wav("pulsar_charge.wav", pulsar_charge())
    write_wav("pulsar_zap.wav", pulsar_zap())
    write_wav("warp.wav", warp())
    write_wav("level_clear.wav", level_clear())
    write_wav("extra_life.wav", extra_life())
    write_wav("spin.wav", spin())


if __name__ == "__main__":
    main()