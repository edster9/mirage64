#!/usr/bin/env python3
# ============================================================================
# Mirage 64 — WAV -> .SMP: sampled sound for the engine's SAMPLE (sw/tools/wav2smp.py)
# ============================================================================
#   python3 sw/tools/wav2smp.py voice.wav VOICE.SMP [--rate 8000]
#   python3 sw/tools/wav2smp.py --tone 500 --seconds 1 TONE.SMP     (a test tone)
#
# How the C64 talked: every sample is written to the sound chip's VOLUME
# register (4 bits: 0-15), thousands of times a second, by an NMI from timer 2
# ($DD00). The 6581's DC offset makes the volume itself audible. This turns any
# WAV (8 or 16 bits, mono or stereo, any rate) into that: resampled to --rate,
# its loudness evened out, 4 bits a sample.
#
# The .SMP file (loaded into banked RAM at the start of a bank, $A000):
#   "SMP", version 1, the timer's latch (2 bytes, little-endian: C64 clock
#   985,248 / rate - 1), then one sample a byte (0-15), then $FF: the end.
# It starts and ends at 15 (full volume, where music leaves the register) and
# glides to and from the sound, so there's no click.
# ============================================================================
import argparse
import math
import struct
import sys
import wave

C64_CLOCK = 985_248          # PAL: the C64 clock the timers count


def read_wav(path):
    with wave.open(path, 'rb') as w:
        ch, width, rate, n = w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getnframes()
        raw = w.readframes(n)
    if width == 1:
        vals = [b - 128 for b in raw]
        full = 128.0
    elif width == 2:
        vals = list(struct.unpack('<%dh' % (len(raw) // 2), raw))
        full = 32768.0
    else:
        sys.exit('wav2smp: 8- or 16-bit WAV files only')
    mono = [sum(vals[i:i + ch]) / (ch * full) for i in range(0, len(vals), ch)]
    return mono, rate


def resample(x, src, dst):
    """Linear interpolation, after a simple low-pass (a box average) when shrinking."""
    if src > dst:
        k = max(1, round(src / dst))
        acc, out = 0.0, []
        for i, v in enumerate(x):
            acc += v
            if i >= k:
                acc -= x[i - k]
            out.append(acc / min(i + 1, k))
        x = out
    n = int(len(x) * dst / src)
    y = []
    for i in range(n):
        t = i * src / dst
        j = int(t)
        f = t - j
        a = x[j]
        b = x[j + 1] if j + 1 < len(x) else a
        y.append(a + (b - a) * f)
    return y


def to_4bit(x, rate):
    mean = sum(x) / len(x) if x else 0
    x = [v - mean for v in x]
    peak = max((abs(v) for v in x), default=0) or 1
    x = [v / peak for v in x]
    # the 4 bits: 0..15 around 7.5; a little compression keeps quiet speech audible
    q = [max(0, min(15, int(round(7.5 + 7.5 * math.copysign(abs(v) ** 0.75, v))))) for v in x]
    glide = max(1, rate // 40)                       # 25 ms from 15 to the sound and back
    start = [round(15 - (15 - q[0]) * i / glide) for i in range(glide)] if q else []
    end = [round(q[-1] + (15 - q[-1]) * i / glide) for i in range(1, glide + 1)] if q else []
    return start + q + end


def main():
    ap = argparse.ArgumentParser(description='WAV -> Mirage 64 .SMP (4-bit samples)')
    ap.add_argument('inputs', nargs='+', help='input.wav OUTPUT.SMP (or only OUTPUT.SMP with --tone)')
    ap.add_argument('--rate', type=int, default=8000, help='samples a second (default 8000)')
    ap.add_argument('--tone', type=float, help='make a sine tone of this many Hz instead')
    ap.add_argument('--seconds', type=float, default=1.0, help='(--tone) how long')
    a = ap.parse_args()
    latch = round(C64_CLOCK / a.rate) - 1
    rate = C64_CLOCK / (latch + 1)                   # what the timer really gives
    if a.tone:
        out = a.inputs[0]
        n = int(rate * a.seconds)
        x = [math.sin(2 * math.pi * a.tone * i / rate) for i in range(n)]
        q = [max(0, min(15, int(round(7.5 + 7.5 * v)))) for v in x]
    else:
        src, out = a.inputs[0], a.inputs[1]
        x, src_rate = read_wav(src)
        q = to_4bit(resample(x, src_rate, rate), int(rate))
    data = b'SMP\x01' + struct.pack('<H', latch) + bytes(q) + b'\xFF'
    with open(out, 'wb') as f:
        f.write(data)
    print(f'{out}: {len(q)} samples, {rate:.0f} a second (latch {latch}), {len(q) / rate:.2f} s, {len(data)} bytes')


if __name__ == '__main__':
    main()
