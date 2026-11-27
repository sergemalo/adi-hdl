#!/usr/bin/env python3
"""ARGUS-93: input vectors and the independent check of the xsim bench of
argus_spectrum_fft (rungs S0-S2). Needs numpy (the RnP venv).

    spectrum_sim.py gen   LOG2N DIR     # DIR/in.hex, 8 frames
    spectrum_sim.py check LOG2N DIR     # reads DIR/in.hex, win.hex, out.hex, status.hex

The oracle is numpy, never the RTL's own table: the window is computed from
its formula for every n (the RTL mirrors a quarter-wave table), the windowed
samples are rounded as specified (half up, to 16 bits) and the spectrum is a
float64 FFT. Checks:

  win      the core's input equals the oracle's windowed samples, bit for bit
  packets  16 + N words per packet, every header and trailer field (flags 0,
           duration 0x00D00000 + sequence). The stream is cut at each fall
           of xfer_req (xfer.txt): a packet cut by a fall is discarded, as
           the DMA's block in flight is; after each rise the stream must
           start on a packet header. A frame not sent must show in the next
           packet's packets_dropped. Without xfer_req falls, all 8 frames
           must be sent; with them (rung S4), at least one packet must be
           dropped at its start and one cut, or the run proves nothing
  status   the trailer's exponent equals the core's status channel
  bias     the mean error over a frame's bins is below BIAS_LSB output LSB
           (2^exponent): truncation in the core gives about -0.9
  bins     (Re + j Im) * 2^exponent against the oracle: every bin's error
           below ERR_DB under the strongest bin, or below FLOOR_DBFS under a
           full-scale tone's bin (32767 N/2), whichever is larger; tones on
           their bins; the tone 60 dB below in frame 7 within 1 dB
  The tone 80 dB below in frame 7 is reported, not checked: one output LSB
  is about 84 dB under the strongest bin (the core keeps it near 2^14).
Exit 0 if all hold (RESULT: PASS), 1 otherwise (RESULT: FAIL).
"""

import sys

import numpy as np

FRAMES = 8
SYNC, SEND = 0x43455053, 0x444E4553
ERR_DB = -70.0          # worst bin error against the strongest bin: about 5 LSB
FLOOR_DBFS = -110.0     # or against a full-scale tone's bin (small signals, exponent 0)
BIAS_LSB = 0.25


def frames(log2n, seed=93):
    """FRAMES frames of N complex int16 samples, and the tone bins to find."""
    n = 1 << log2n
    t = np.arange(n)
    rng = np.random.default_rng(seed)
    tone = lambda a, k: a * np.exp(2j * np.pi * k * t / n)
    noise = lambda s: s * (rng.standard_normal(n) + 1j * rng.standard_normal(n))
    out, peaks = [], []
    specs = [
        (tone(32767, n // 8 + 3), n // 8 + 3),                    # full scale
        (tone(327.67, -(n // 5)) + noise(30), -(n // 5)),          # -40 dBFS
        (1000 + tone(8000, 5), 5),                                 # DC + tone
        (noise(6000), None),                                       # noise
        (tone(20000, n // 4 + 0.5), None),                         # between bins
        (tone(8, 17) + noise(1), 17),                              # tiny
        (np.round(tone(1800, -33) + noise(2)) * 16, -33),          # 12 bits << 4
        (tone(30000, n // 10) + tone(30, n // 3) + tone(3, -(n // 3)), n // 10),   # 0, -60, -80 dB
    ]
    for z, k in specs:
        q = lambda v: np.clip(np.round(v), -32768, 32767).astype(np.int64)
        out.append(q(z.real) + 1j * q(z.imag))
        peaks.append(k)
    return out, peaks


def window(log2n):
    n = 1 << log2n
    return np.floor(65536 * (0.5 - 0.5 * np.cos(2 * np.pi * np.arange(n) / n)) + 0.5).astype(np.int64)


def windowed(x, w):
    """Half-up rounding of x * w / 65536, I and Q separately."""
    r = lambda v: (v.astype(np.int64) * w + 32768) >> 16
    return r(x.real) + 1j * r(x.imag)


def s16(v):
    v = np.asarray(v, np.int64) & 0xFFFF
    return np.where(v >= 0x8000, v - 0x10000, v)


def pack(z):
    return ((s16(z.imag.astype(np.int64)) & 0xFFFF) << 16) | (s16(z.real.astype(np.int64)) & 0xFFFF)


def unpack(words):
    words = np.asarray(words, np.int64)
    return s16(words) + 1j * s16(words >> 16)


def read_hex(path):
    with open(path) as f:
        return np.array([int(l, 16) for l in f if l.strip()], np.int64)


def gen(log2n, d):
    fr, _ = frames(log2n)
    with open(d + "/in.hex", "w") as f:
        for x in fr:
            for v in pack(x):
                f.write("%08x\n" % v)


def check(log2n, d):
    n = 1 << log2n
    pw = n + 16
    fr, peaks = frames(log2n)
    w = window(log2n)
    xw = [windowed(x, w) for x in fr]
    results = []

    def report(name, ok, detail):
        results.append(ok)
        print("check %-8s %s  %s" % (name, "ok  " if ok else "FAIL", detail))

    # win: the core's input, bit for bit
    win = read_hex(d + "/win.hex")
    want = np.concatenate([pack(z) for z in xw])
    if len(win) != len(want):
        report("win", False, "%d samples into the core, expected %d" % (len(win), len(want)))
    else:
        bad = np.flatnonzero(win != want)
        report("win", not len(bad), "%d of %d windowed samples differ%s"
               % (len(bad), len(want), "" if not len(bad) else " (first at %d)" % bad[0]))

    # packets, cut into DMA segments at each xfer_req edge
    out = read_hex(d + "/out.hex")
    events = []
    try:
        with open(d + "/xfer.txt") as f:
            events = [(l.split()[0], int(l.split()[1])) for l in f if l.strip()]
    except FileNotFoundError:
        pass
    problems, got = [], {}          # got: frame -> packet words
    bounds = [0] + [w for _, w in events] + [len(out)]
    kinds = ["R"] + [e for e, _ in events]
    cut = 0
    for seg in range(len(bounds) - 1):
        a, b = bounds[seg], bounds[seg + 1]
        if kinds[seg] == "F":
            if a != b:
                problems.append("%d words while xfer_req was low" % (b - a))
            continue
        w = out[a:b]
        npk, rest = divmod(len(w), pw)
        if rest:
            if seg + 1 < len(kinds) and kinds[seg + 1] == "F":
                cut += 1            # the block in flight: discarded
            else:
                problems.append("segment at word %d: %d words, not whole packets" % (a, len(w)))
        for q in range(npk + (1 if rest else 0)):
            pk = w[q * pw:(q + 1) * pw]
            if pk[0] != SYNC:
                problems.append("word %d: 0x%08X where a packet header must start" % (a + q * pw, pk[0]))
                break
            if q < npk:
                f = int(pk[2]) - 100
                if not 0 <= f < FRAMES or f in got or (got and f < max(got)):
                    problems.append("word %d: sequence %d out of order" % (a + q * pw, pk[2]))
                    break
                got[f] = pk
    dropped_before = 0
    for f in range(FRAMES):
        if f not in got:
            dropped_before += 1
            continue
        p = got[f]
        h, t = p[:8], p[8 + n:]
        want_h = [SYNC, 1 | (f & 1) << 8 | (f >> 1 & 3) << 9 | log2n << 11, 100 + f, dropped_before,
                  (2**32 + f * 458752) & 0xFFFFFFFF, (2**32 + f * 458752) >> 32, 3 * f, 0]
        for i, (gv, exp) in enumerate(zip(h, want_h)):
            if gv != exp:
                problems.append("packet %d header word %d: 0x%08X, expected 0x%08X" % (f, i, gv, exp))
        if t[0] != SEND or t[2] != 100 + f or t[1] > 31 or t[3] != 0xD00000 + 100 + f or any(t[4:]):
            problems.append("packet %d trailer %s" % (f, " ".join("%08X" % v for v in t)))
    sent = sorted(got)
    if not events and len(sent) != FRAMES:
        problems.append("%d packets, expected %d" % (len(sent), FRAMES))
    at_start = FRAMES - len(sent) - cut
    if events and not problems and (cut == 0 or at_start == 0):
        problems.append("coverage: %d dropped at start, %d cut: need both" % (at_start, cut))
    report("packets", not problems, "; ".join(problems[:3]) or
           "%d packets, every field as expected%s" % (len(sent), "" if not events else
           "; %d dropped at start, %d cut, counted" % (at_start, cut)))

    # status: the core's own exponent, for every frame
    st = [int(v) & 0x1F for v in read_hex(d + "/status.hex")]
    exps = {f: int(got[f][9 + n]) for f in sent}
    ok = len(st) == FRAMES and all(st[f] == exps[f] for f in sent)
    report("status", ok, "trailer exponents %s, status channel %s" % ([exps[f] for f in sent], st))

    # bins against the float64 oracle
    fs_bin = 32767 * n / 2
    bias_problems, problems, worst, worst_bias, weak80 = [], [], -999.0, 0.0, None
    for f in sent:
        p = got[f]
        lsb = 2.0 ** exps[f]
        hw = unpack(p[8:8 + n]) * lsb
        ref = np.fft.fft(xw[f])
        err = hw - ref
        bias = abs(err.mean()) / lsb
        worst_bias = max(worst_bias, bias)
        if bias > BIAS_LSB:
            bias_problems.append("frame %d: mean error %.2f%+.2fj LSB"
                                 % (f, (err.mean() / lsb).real, (err.mean() / lsb).imag))
        limit = max(np.max(np.abs(ref)) * 10 ** (ERR_DB / 20), fs_bin * 10 ** (FLOOR_DBFS / 20))
        margin = 20 * np.log10(np.max(np.abs(err)) / limit)
        worst = max(worst, margin)
        if margin > 0:
            problems.append("frame %d: error %.1f dB over the limit" % (f, margin))
        if peaks[f] is not None and int(np.argmax(np.abs(hw))) != peaks[f] % n:
            problems.append("frame %d: peak on bin %d, tone on %d" % (f, np.argmax(np.abs(hw)), peaks[f] % n))
        if f == 7:
            k60, k80 = (n // 3) % n, -(n // 3) % n
            diff = 20 * np.log10(abs(hw[k60]) / abs(ref[k60]))
            if abs(diff) > 1.0:
                problems.append("frame 7: the -60 dB tone %.2f dB off" % diff)
            weak80 = 20 * np.log10(max(abs(hw[k80]), 1e-30) / abs(ref[k80]))
    report("bias", not bias_problems, "; ".join(bias_problems[:3]) or
           "worst mean error %.3f LSB (limit %.2f)" % (worst_bias, BIAS_LSB))
    report("bins", not problems, "; ".join(problems[:3]) or
           "worst error %.1f dB under its limit; tones on their bins; -60 dB tone within 1 dB"
           % -worst)
    if weak80 is not None:
        print("info  the -80 dB tone of frame 7 reads %+.2f dB off (not checked)" % weak80)

    print("RESULT: %s" % ("PASS" if all(results) else "FAIL"))
    return 0 if all(results) else 1


if __name__ == "__main__":
    cmd, log2n, d = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    sys.exit(gen(log2n, d) or 0 if cmd == "gen" else check(log2n, d))
