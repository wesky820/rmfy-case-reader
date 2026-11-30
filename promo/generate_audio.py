#!/usr/bin/env python3
"""
Dependency-free pure-Python stereo 44.1 kHz acoustic synthesizer for rmfy-case-reader v0.4.0 Promo Film.
Requires ONLY Python 3 standard library (math, array, struct, wave, random).

Acoustic Layers:
1. Warm Felt Piano (unison stereo detuning, piano string inharmonicity, velvet hammer thump, faster high-partial felt damping)
   Progression (10 bars x 3.6s = 36.0s):
   Fmaj9 -> Cmaj7/E -> Dm9 -> Bbmaj9 -> Fmaj9/A -> Gm9 -> Am7 -> Bbmaj9 -> C9sus4 -> Fmaj9
2. Warm Sub-Octave Cello / Pad Bed (low-register warmth under Acts 2-6)
3. Exact frame-synced Tactile Wood/PBT Keystrokes (Act 2 typing) & Soft Mouse Clicks
4. Harmonic Marimba / Glass UI Chimes synced to Act 1, Act 3 (#citecard & margin note), Act 4 (⌥⌘K & copy & AI flash), Act 5 (Tri-platform family reveal)
5. Multi-tap Damped Stereo Hall Reverb + Smooth Soft-Knee Limiter (peak <= -1.8 dBFS) + 1.85s Cosine Fade-Out
"""

import math
import os
import random
import struct
import sys
import wave
from array import array

SR = 44100
DURATION = 36.0
N_SAMPLES = int(SR * DURATION)
OUT_WAV = sys.argv[1] if len(sys.argv) > 1 else "/tmp/rmfy-promo-build/soundtrack.wav"

NOTE_SEMI = {
    "C": 0, "C#": 1, "Db": 1, "D": 2, "D#": 3, "Eb": 3,
    "E": 4, "F": 5, "F#": 6, "Gb": 6, "G": 7, "G#": 8,
    "Ab": 8, "A": 9, "A#": 10, "Bb": 10, "B": 11
}


def note_freq(name: str) -> float:
    if len(name) == 3:
        pitch, octave = name[:2], int(name[2])
    else:
        pitch, octave = name[0], int(name[1])
    midi = 12 * (octave + 1) + NOTE_SEMI[pitch]
    return 440.0 * (2.0 ** ((midi - 69) / 12.0))


def damped_sine_add(dst: array, freq: float, decay_rate: float, amp: float, phase: float = 0.0, n_len: int = 0):
    """Fastphasor recursive damped sinusoid — zero trig/exp calls in inner loop."""
    if n_len <= 0:
        n_len = len(dst)
    w = 2.0 * math.pi * freq / SR
    r = math.exp(-decay_rate / SR)
    rc = r * math.cos(w)
    rs = r * math.sin(w)
    re = amp * math.cos(phase)
    im = amp * math.sin(phase)
    for i in range(n_len):
        dst[i] += im
        n_re = re * rc - im * rs
        im = re * rs + im * rc
        re = n_re


def build_felt_piano_voice(note_name: str, dur: float = 3.85):
    """Synthesize a stereo warm felt-piano note (L, R arrays)."""
    freq = note_freq(note_name)
    n = int(SR * dur)
    buf_l = array("d", [0.0]) * n
    buf_r = array("d", [0.0]) * n

    # Piano string inharmonicity coefficient
    B = 0.00016
    det = 2.0 ** (0.85 / 1200.0)
    f1 = freq
    f2 = freq * 2.0 * math.sqrt(1.0 + 4.0 * B)
    f3 = freq * 3.0 * math.sqrt(1.0 + 9.0 * B)
    f4 = freq * 4.0 * math.sqrt(1.0 + 16.0 * B)

    # Fundamental unison pair (warm stereo spread)
    d1 = 0.68 + freq / 920.0
    damped_sine_add(buf_l, f1 * det, d1, 1.00, 0.0, n)
    damped_sine_add(buf_r, f1 / det, d1, 1.00, 0.22, n)

    # Soft overtones with felt-damped rapid upper decay (never harsh or metallic)
    body = array("d", [0.0]) * n
    damped_sine_add(body, f2, 1.55 + freq / 460.0, 0.29, 0.55, n)
    damped_sine_add(body, f3, 2.95 + freq / 300.0, 0.082, 1.15, n)
    if f4 < 4200.0:
        damped_sine_add(body, f4, 5.10 + freq / 220.0, 0.020, 1.85, n)

    # Soft velvet felt-hammer thump (~195 Hz, first 35ms)
    damped_sine_add(body, 195.0, 92.0, 0.048, 0.1, min(n, int(0.05 * SR)))

    # Apply soft 12ms velvet attack & smooth cosine tail release
    att_n = min(int(0.045 * SR), n)
    rel_n = min(int(0.18 * SR), n // 3)
    rel_start = n - rel_n

    for i in range(n):
        b = body[i]
        l_val = buf_l[i] + b
        r_val = buf_r[i] + b
        if i < att_n:
            env = 1.0 - math.exp(-i / (0.011 * SR))
            l_val *= env
            r_val *= env
        if i >= rel_start:
            u = (i - rel_start) / rel_n
            env = 0.5 * (1.0 + math.cos(math.pi * u))
            l_val *= env
            r_val *= env
        buf_l[i] = l_val * 0.20
        buf_r[i] = r_val * 0.20

    return buf_l, buf_r


def main():
    rng = random.Random(20260405)
    mix_l = array("d", [0.0]) * N_SAMPLES
    mix_r = array("d", [0.0]) * N_SAMPLES
    rev_l = array("d", [0.0]) * N_SAMPLES
    rev_r = array("d", [0.0]) * N_SAMPLES

    piano_cache = {}

    def get_piano(note_name: str):
        if note_name not in piano_cache:
            piano_cache[note_name] = build_felt_piano_voice(note_name, 3.85)
        return piano_cache[note_name]

    def mix_in(start_s: float, src_l: array, src_r: array, gain_l: float = 1.0, gain_r: float = 1.0, rev_send: float = 0.32, max_dur: float = 0.0):
        i0 = int(round(start_s * SR))
        if i0 >= N_SAMPLES or i0 < 0:
            return
        n = min(len(src_l), N_SAMPLES - i0)
        if max_dur > 0:
            n = min(n, int(max_dur * SR))
        rl_g = gain_l * rev_send
        rr_g = gain_r * rev_send
        for i in range(n):
            sl = src_l[i]
            sr = src_r[i]
            idx = i0 + i
            mix_l[idx] += sl * gain_l
            mix_r[idx] += sr * gain_r
            rev_l[idx] += sl * rl_g
            rev_r[idx] += sr * rr_g

    # 1. 10-Bar Warm Felt Piano Progression (3.6s/bar = 36.0s)
    bars = [
        (0.18, "F2",  ["C3", "A3", "E4", "G4", "C4", "A3"], 0.76),
        (3.60, "E2",  ["C3", "G3", "B3", "E4", "G4", "B3"], 0.80),
        (7.20, "D2",  ["A2", "F3", "C4", "E4", "A4", "E4"], 0.78),
        (10.80, "Bb1", ["F2", "D3", "A3", "C4", "F4", "D4"], 0.82),
        (14.40, "A2",  ["F3", "C4", "E4", "G4", "A4", "E4"], 0.84),
        (18.00, "G2",  ["D3", "Bb3", "F4", "A4", "G4", "D4"], 0.80),
        (21.60, "A2",  ["E3", "G3", "C4", "E4", "G4", "C4"], 0.80),
        (25.20, "Bb1", ["F2", "D3", "A3", "C4", "F4", "A4"], 0.92),
        (28.80, "C2",  ["G2", "Bb3", "D4", "F4", "G4", "D4"], 0.85),
        (32.10, "F2",  ["C3", "A3", "E4", "G4", "C5"], 0.88),
    ]

    for b_start, bass_note, arp, vscale in bars:
        bl, br = get_piano(bass_note)
        mix_in(b_start, bl, br, 0.68 * vscale, 0.58 * vscale, rev_send=0.35)

        if len(arp) == 5:
            for idx, nn in enumerate(arp):
                nl, nr = get_piano(nn)
                pan = -0.24 + 0.12 * idx
                gl = (0.58 - idx * 0.03) * vscale * (1.0 - pan * 0.35)
                gr = (0.58 - idx * 0.03) * vscale * (1.0 + pan * 0.35)
                mix_in(b_start + 0.075 * idx, nl, nr, gl, gr, rev_send=0.44)
        else:
            step = 0.56
            for idx, nn in enumerate(arp):
                nl, nr = get_piano(nn)
                jitter = rng.uniform(-0.011, 0.011)
                pan = -0.28 + 0.12 * (idx % 5)
                vel = (0.52 if idx % 2 == 1 else 0.60) * vscale
                gl = vel * (1.0 - pan * 0.35)
                gr = vel * (1.0 + pan * 0.35)
                mix_in(b_start + 0.24 + idx * step + jitter, nl, nr, gl, gr, rev_send=0.38, max_dur=2.95)

    # 2. Warm Low Cello / Pad Swells
    pad_chords = [
        (3.8, 7.4, ["C2", "G2", "E3"]),
        (7.4, 11.0, ["D2", "A2", "F3"]),
        (11.0, 18.0, ["Bb1", "F2", "D3"]),
        (18.0, 25.2, ["G2", "D3", "F3"]),
        (25.2, 32.0, ["Bb1", "F2", "D3", "A3"]),
        (32.0, 35.5, ["F2", "C3", "A3"]),
    ]
    for p0, p1, pnotes in pad_chords:
        dur = p1 - p0 + 0.7
        n = int(dur * SR)
        pl = array("d", [0.0]) * n
        pr = array("d", [0.0]) * n
        for k, pn in enumerate(pnotes):
            f = note_freq(pn)
            damped_sine_add(pl, f * 1.001, 0.05, 0.024, k * 0.7, n)
            damped_sine_add(pr, f * 0.999, 0.05, 0.024, k * 0.7 + 0.4, n)
        for i in range(n):
            env = math.sin(math.pi * (i / n)) ** 1.3
            pl[i] *= env
            pr[i] *= env
        mix_in(p0, pl, pr, 1.0, 1.0, rev_send=0.45)

    # 3. Synced Tactile Wood/Mechanical Keystrokes (Act 2 typing)
    key_times = [
        5.90, 6.07, 6.24, 6.44,
        6.62, 6.77, 6.91, 7.05, 7.20, 7.38,
        7.58, 7.75, 7.92, 8.09, 8.26
    ]
    kn = int(0.025 * SR)
    for idx, kt in enumerate(key_times):
        kl = array("d", [0.0]) * kn
        f_wood = 760.0 + (idx % 4) * 42.0
        f_cap = 1820.0 + (idx % 3) * 85.0
        vel = 0.052 if idx in (3, 9) else 0.044
        damped_sine_add(kl, f_wood, 260.0, 0.68 * vel, 0.0, kn)
        damped_sine_add(kl, f_cap, 520.0, 0.32 * vel, 0.2, kn)
        mix_in(kt, kl, kl, 1.12, 0.86, rev_send=0.06)

    # 4. Soft Tactile Mouse Clicks
    click_times = [5.65, 8.70, 10.25, 14.20, 17.55, 20.85, 24.35]
    cn = int(0.018 * SR)
    c_buf = array("d", [0.0]) * cn
    damped_sine_add(c_buf, 520.0, 340.0, 0.046, 0.0, cn)
    damped_sine_add(c_buf, 1180.0, 620.0, 0.020, 0.3, cn)
    for ct in click_times:
        mix_in(ct, c_buf, c_buf, 1.0, 1.0, rev_send=0.05)

    # 5. Harmonic Marimba / Glass UI Chimes synced to Storyboard Events
    def add_chime(notes, start_t: float, spacing: float = 0.052, vel: float = 0.062, decay: float = 4.2):
        dn = int(1.2 * SR)
        for idx, nn in enumerate(notes):
            cb = array("d", [0.0]) * dn
            f = note_freq(nn)
            damped_sine_add(cb, f, decay, vel, 0.0, dn)
            damped_sine_add(cb, f * 2.0, decay * 2.1, vel * 0.22, 0.4, dn)
            att = int(0.018 * SR)
            for i in range(att):
                cb[i] *= (1.0 - math.exp(-i / (0.0045 * SR)))
            pan_l = 0.92 + 0.08 * (idx % 2)
            pan_r = 1.08 - 0.08 * (idx % 2)
            mix_in(start_t + idx * spacing, cb, cb, pan_l, pan_r, rev_send=0.38)

    add_chime(["C5", "G5"], 0.26, spacing=0.09, vel=0.052, decay=3.2)            # Act 1 emblem bloom
    add_chime(["C5", "F5", "A5"], 14.21, spacing=0.05, vel=0.064, decay=4.5)     # Act 3 #citecard popover
    add_chime(["A4", "E5"], 17.60, spacing=0.06, vel=0.058, decay=4.6)           # Act 3 margin note align
    add_chime(["F4", "C5", "G5"], 19.58, spacing=0.042, vel=0.066, decay=4.0)    # Act 4A ⌥⌘K summon
    add_chime(["C5", "G5"], 20.88, spacing=0.048, vel=0.060, decay=5.2)          # Act 4A copy toast
    add_chime(["A4", "F5"], 24.35, spacing=0.045, vel=0.054, decay=4.8)          # Act 4B AI paragraph flash
    add_chime(["Bb3", "F4", "C5", "D5", "F5"], 25.65, spacing=0.065, vel=0.062, decay=3.0)  # Act 5 family reveal

    # 6. True Recursive Damped Schroeder Stereo Hall Reverb (4 parallel low-pass comb filters per channel)
    comb_specs = [
        (int(0.0297 * SR), int(0.0319 * SR), 0.74),
        (int(0.0371 * SR), int(0.0393 * SR), 0.71),
        (int(0.0437 * SR), int(0.0461 * SR), 0.68),
        (int(0.0533 * SR), int(0.0557 * SR), 0.65),
    ]
    wet_l = array("d", [0.0]) * N_SAMPLES
    wet_r = array("d", [0.0]) * N_SAMPLES

    for dl_len, dr_len, fb in comb_specs:
        dl_line = array("d", [0.0]) * dl_len
        dr_line = array("d", [0.0]) * dr_len
        lp_l = 0.0
        lp_r = 0.0
        idx_l = 0
        idx_r = 0
        for i in range(N_SAMPLES):
            out_dl = dl_line[idx_l]
            lp_l = 0.62 * out_dl + 0.38 * lp_l
            dl_line[idx_l] = rev_l[i] + lp_l * fb
            idx_l += 1
            if idx_l == dl_len:
                idx_l = 0

            out_dr = dr_line[idx_r]
            lp_r = 0.62 * out_dr + 0.38 * lp_r
            dr_line[idx_r] = rev_r[i] + lp_r * fb
            idx_r += 1
            if idx_r == dr_len:
                idx_r = 0

            wet_l[i] += out_dl * 0.21 + out_dr * 0.06
            wet_r[i] += out_dr * 0.21 + out_dl * 0.06

    # Combine dry + wet, apply 80ms fade-in, 1.85s end fade-out, soft-knee saturation & -2.0 dBFS peak ceiling
    fi = int(0.08 * SR)
    fo = int(1.85 * SR)
    fo_start = N_SAMPLES - fo

    peak = 1e-6
    for i in range(N_SAMPLES):
        l_val = mix_l[i] + wet_l[i]
        r_val = mix_r[i] + wet_r[i]
        if i < fi:
            g = i / fi
            l_val *= g
            r_val *= g
        elif i >= fo_start:
            g = 0.5 * (1.0 + math.cos(math.pi * (i - fo_start) / fo))
            l_val *= g
            r_val *= g
        l_val = math.tanh(l_val * 1.12)
        r_val = math.tanh(r_val * 1.12)
        mix_l[i] = l_val
        mix_r[i] = r_val
        al = abs(l_val)
        ar = abs(r_val)
        if al > peak:
            peak = al
        if ar > peak:
            peak = ar

    target_linear = 10.0 ** (-2.0 / 20.0)  # -2.0 dBFS (strictly <= -1.5 dBFS requirement)
    scale = target_linear / peak

    pcm = array("h", [0]) * (N_SAMPLES * 2)
    sum_sq = 0.0
    max_abs = 0.0
    for i in range(N_SAMPLES):
        lv = mix_l[i] * scale
        rv = mix_r[i] * scale
        sum_sq += lv * lv + rv * rv
        if abs(lv) > max_abs:
            max_abs = abs(lv)
        if abs(rv) > max_abs:
            max_abs = abs(rv)
        pcm[2 * i] = int(round(lv * 32767.0))
        pcm[2 * i + 1] = int(round(rv * 32767.0))

    if sys.byteorder != "little":
        pcm.byteswap()

    os.makedirs(os.path.dirname(os.path.abspath(OUT_WAV)), exist_ok=True)
    with wave.open(OUT_WAV, "wb") as wf:
        wf.setnchannels(2)
        wf.setsampwidth(2)
        wf.setframerate(SR)
        wf.writeframes(pcm.tobytes())

    peak_db = 20.0 * math.log10(max(max_abs, 1e-9))
    rms_db = 20.0 * math.log10(math.sqrt(sum_sq / (2.0 * N_SAMPLES)))
    print(f"[audio] Synthesized {OUT_WAV} | {DURATION:.2f}s stereo 44.1kHz | peak={peak_db:.2f} dBFS | rms={rms_db:.2f} dBFS")


if __name__ == "__main__":
    main()
