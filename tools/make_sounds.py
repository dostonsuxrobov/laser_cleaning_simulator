"""Synthesises the machine sounds of the Gearworks level.

    blender --background --python tools/make_sounds.py

(Any Python with numpy works; Blender ships one.) Writes 16-bit mono WAV
files into audio/.
"""

import os
import wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.normpath(os.path.join(HERE, "..", "audio"))
RATE = 22050
rng = np.random.default_rng(7)


def save(name, samples, peak=0.85):
    samples = samples / max(np.abs(samples).max(), 1e-9) * peak
    data = (samples * 32767.0).astype("<i2")
    with wave.open(os.path.join(OUT, name), "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(RATE)
        f.writeframes(data.tobytes())
    print("wrote", name, "%.2fs" % (len(samples) / RATE))


def lowpass(x, cutoff):
    """One-pole low-pass, run forward."""
    a = np.exp(-2.0 * np.pi * cutoff / RATE)
    out = np.empty_like(x)
    acc = 0.0
    for i, v in enumerate(x):
        acc = a * acc + (1.0 - a) * v
        out[i] = acc
    return out


def highpass(x, cutoff):
    return x - lowpass(x, cutoff)


def machine_loop():
    """Seamless loop: low hum, meshing teeth, a clank every half second."""
    length = 6.0
    n = int(RATE * length)
    t = np.arange(n) / RATE
    # Every frequency is a multiple of 1/length, so the loop closes exactly.
    hum = 0.9 * np.sin(2 * np.pi * 48 * t) + 0.5 * np.sin(2 * np.pi * 96 * t + 0.6) + 0.25 * np.sin(2 * np.pi * 144 * t + 1.3)
    hum *= 0.8 + 0.2 * np.sin(2 * np.pi * 2.0 * t)

    noise = rng.standard_normal(n)
    noise = np.concatenate([noise, noise[:2000]])
    rattle = highpass(lowpass(noise, 1800), 300)[:n]
    # Crossfade the tail into the head so the filtered noise loops cleanly.
    fade = 1500
    ramp = np.linspace(0.0, 1.0, fade)
    rattle[:fade] = rattle[:fade] * ramp + rattle[-fade:] * (1.0 - ramp)
    rattle *= 0.35 * (0.55 + 0.45 * np.sin(2 * np.pi * 12.0 * t) ** 2)

    clank = np.zeros(n)
    step = RATE // 2
    burst_len = int(RATE * 0.16)
    bt = np.arange(burst_len) / RATE
    for k in range(int(length * 2)):
        accent = 1.0 if k % 2 == 0 else 0.6
        burst = np.exp(-bt * 34.0) * (np.sin(2 * np.pi * 210 * bt) + 0.6 * np.sin(2 * np.pi * 517 * bt) + 0.4 * rng.standard_normal(burst_len))
        start = k * step
        clank[start:start + burst_len] += accent * burst
    return hum * 0.55 + rattle + clank * 0.5


def gear_groan():
    """Stuck metal giving way: gliding inharmonic partials with a rough tremolo."""
    length = 1.4
    n = int(RATE * length)
    t = np.arange(n) / RATE
    glide = 1.0 - 0.14 * (t / length)
    out = np.zeros(n)
    for freq, amp in ((178.0, 1.0), (301.0, 0.7), (463.0, 0.5), (712.0, 0.35), (1090.0, 0.2)):
        phase = 2 * np.pi * np.cumsum(freq * glide) / RATE
        out += amp * np.sin(phase)
    rough = 0.55 + 0.45 * np.sign(np.sin(2 * np.pi * 31.0 * t * glide))
    env = np.minimum(t / 0.04, 1.0) * np.exp(-t * 2.2)
    knock = np.exp(-t * 60.0) * rng.standard_normal(n) * 1.5
    return out * rough * env + lowpass(knock, 900)


def steam_hiss():
    length = 3.0
    n = int(RATE * length)
    t = np.arange(n) / RATE
    noise = highpass(rng.standard_normal(n), 2200)
    env = np.minimum(t / 0.05, 1.0) * (0.25 + 0.75 * np.exp(-t * 1.6)) * np.minimum((length - t) / 0.4, 1.0)
    return noise * env


def lamp_clunk():
    length = 0.3
    n = int(RATE * length)
    t = np.arange(n) / RATE
    thunk = np.sin(2 * np.pi * 92 * t) * np.exp(-t * 26.0)
    click = lowpass(rng.standard_normal(n), 3000) * np.exp(-t * 120.0)
    return thunk + 0.6 * click


def main():
    os.makedirs(OUT, exist_ok=True)
    save("machine_loop.wav", machine_loop(), 0.8)
    save("gear_groan.wav", gear_groan(), 0.8)
    save("steam_hiss.wav", steam_hiss(), 0.6)
    save("lamp_clunk.wav", lamp_clunk(), 0.8)


main()
