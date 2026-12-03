#!/usr/bin/env python3
"""ARGUS-117, rung D.3: check tb_fir_phase's record (stdlib only).

    fp_sim.py check DIR

DIR holds lines.txt from the bench. Every check prints
"check NAME PASS|FAIL detail"; the last line is "RESULT: PASS" or
"RESULT: FAIL". Exit 0 on PASS, 1 on FAIL, 3 on a usage error.

The model is written from the blocks' stated arithmetic, not from the RTL:
  FIR    y[n] = sat16(floor((sum_k h[k] x[n-k] + 2^15) / 2^16)), Q2.16 taps,
         21 taps; lanes 0, 1 (the reference channel) are always identity
  PHASE  I' = sat16(floor((a I - b Q + 2^15) / 2^16)),
         Q' = sat16(floor((b I + a Q + 2^15) / 2^16)), per channel (I, Q lanes)
  sat    1 when that output sample was clamped
Pipeline delays, in samples (valid on every clock): FIR 9 after the newest tap
(identity, on the centre tap, reads as 19), PHASE 4 (fir_i0.v and chan_delay.v
headers; phase_rot.v LATENCY). The latency check measures them on phase 1
and requires exactly these.

Checks:
  regs     reset values: IDs FIR8 and PHG4, FIR coeff_frac 16 and PHASE 16,
           CTRL 0, every FIR tap and PHASE a, b of both banks at identity
  latency  phase 1: FIR output = input 19 samples earlier on every lane,
           PHASE output = FIR output 4 samples earlier
  idle1/4  phases 1 and 4: chain output = input 23 samples earlier, bit for
           bit, every lane, full-scale input (-32768 included); no sat bit
  model2/3 phases 2 and 3: FIR and PHASE outputs and sat bits as the model
  gain     phase 3: clamped samples exist on every lane given a gain above 1,
           each reads +32767 or -32768 and raises its sat bit
  crpa     every recorded clock: our FIR and PHASE data equal CRPA's
           unmodified source, bit for bit
A phase's first 64 samples are skipped by the model checks (the bank swap
crosses into the clock and the taps fill); crpa checks every clock.
"""

import sys

NC, CENTER, FRAC = 21, 10, 16
D_FIR, D_PHS = 19, 4             # samples, measured against on phase 1
P_FIR = D_FIR - CENTER           # FIR pipeline after the newest tap
SKIP = 64
MAXV, MINV = 32767, -32768


def s16(v):
    return v - 65536 if v & 0x8000 else v


def s18(v):
    v &= 0x3FFFF
    return v - 0x40000 if v & 0x20000 else v


def sat(y):
    return (MAXV, True) if y > MAXV else (MINV, True) if y < MINV else (y, False)


def parse(d):
    beats, taps, rot, regs = [], {}, {}, []
    with open(f"{d}/lines.txt") as fh:
        for line in fh:
            p = line.split()
            if p[0] == "B":
                v = [int(t, 16) for t in p[2:]]
                beats.append(dict(ph=int(p[1]),
                                  x=[s16(t) for t in v[0:8]], f=[s16(t) for t in v[8:16]],
                                  fs=v[16], p=[s16(t) for t in v[17:25]], ps=v[25],
                                  cf=[s16(t) for t in v[26:34]], cp=[s16(t) for t in v[34:42]]))
            elif p[0] == "F":
                taps[(int(p[1]), int(p[2]))] = [s18(int(t, 16)) for t in p[3:]]
            elif p[0] == "P":
                rot[(int(p[1]), int(p[2]))] = (s18(int(p[3], 16)), s18(int(p[4], 16)))
            elif p[0] == "R":
                regs.append((int(p[1]), int(p[2], 16), int(p[3], 16)))
    return beats, taps, rot, regs


def fir_model(xs, n, h):
    acc = sum(h[k] * xs[n - k] for k in range(NC) if n - k >= 0)
    return sat((acc + (1 << (FRAC - 1))) >> FRAC)


def rot_model(i, q, a, b):
    yi = sat((a * i - b * q + (1 << (FRAC - 1))) >> FRAC)
    yq = sat((b * i + a * q + (1 << (FRAC - 1))) >> FRAC)
    return yi, yq


def main(argv):
    if len(argv) != 2 or argv[0] != "check":
        print(__doc__)
        return 3
    beats, taps, rot, regs = parse(argv[1])
    fails = 0

    def report(name, ok, detail):
        nonlocal fails
        print(f"check {name:<7} {'PASS' if ok else 'FAIL'} {detail}")
        fails += not ok

    ident = [65536 if k == CENTER else 0 for k in range(NC)]

    # ------------------------------------------------------------ regs
    bad = []
    for blk, addr, val in regs:
        if addr == 0x0000:
            want = 0x46495238 if blk == 0 else 0x50484734
        elif addr == 0x0008:
            want = 16
        elif addr == 0x000C:
            continue                     # read again after each flip
        elif blk == 0:
            want = 65536 if (addr & 0x7F) // 4 == CENTER else 0
        else:
            want = 0 if addr & 4 else 65536
        if (val & 0xFFFFFFFF) != want and not (blk == 0 and addr >= 0x8000 and s18(val) == want):
            bad.append(f"{'FIR' if blk == 0 else 'PHASE'} {addr:04x}={val:08x} (want {want:x})")
    first_ctrl = [v for b, a, v in regs if a == 0x000C][:2]
    report("regs", not bad and first_ctrl == [0, 0] and len(regs) > 260,
           "; ".join(bad[:4]) or f"{len(regs)} reads: IDs FIR8, PHG4; coeff_frac 16; "
           "CTRL 0; every tap and a, b of both banks at identity after reset")

    n_all = len(beats)
    xs = [[b["x"][k] for b in beats] for k in range(8)]
    fs = [[b["f"][k] for b in beats] for k in range(8)]
    ps = [[b["p"][k] for b in beats] for k in range(8)]

    def span(ph):
        idx = [i for i, b in enumerate(beats) if b["ph"] == ph]
        return idx[SKIP:] if idx else []

    # ------------------------------------------------------------ latency
    def lag(src, dst, k, idx):
        for d in range(0, 40):
            if all(i - d >= 0 and dst[k][i] == src[k][i - d] for i in idx):
                return d
        return None

    idx1 = span(1)
    fl = [lag(xs, fs, k, idx1) for k in range(8)]
    pl = [lag(fs, ps, k, idx1) for k in range(8)]
    report("latency", fl == [D_FIR] * 8 and pl == [D_PHS] * 8,
           f"FIR {fl}, PHASE {pl} samples (want {D_FIR} and {D_PHS} on every lane)")

    # ------------------------------------------------------------ idle
    for ph in (1, 4):
        idx = span(ph)
        err = None
        for i in idx:
            for k in range(8):
                want = xs[k][i - D_FIR - D_PHS]
                if ps[k][i] != want:
                    err = f"sample {i} lane {k}: input {want}, read {ps[k][i]}"
                    break
            if err:
                break
            if beats[i]["fs"] or beats[i]["ps"]:
                err = f"sample {i}: sat bits {beats[i]['fs']:02x} {beats[i]['ps']:02x}"
                break
        extremes = sum(1 for i in idx for k in range(8) if xs[k][i - D_FIR - D_PHS] == MINV)
        report(f"idle{ph}", err is None and len(idx) > 4000 and extremes > 100,
               err or f"{len(idx)} samples x 8 lanes = input {D_FIR + D_PHS} samples earlier, "
               f"bit for bit ({extremes} at -32768); no sat bit")

    # ------------------------------------------------------------ model
    clamped = {}
    for ph in (2, 3):
        idx = span(ph)
        err, nclamp = None, [0] * 8
        for i in idx:
            for k in range(8):
                h = taps[(ph, k)] if k >= 2 else ident
                want, s = fir_model(xs[k], i - P_FIR, h)
                if fs[k][i] != want or bool(beats[i]["fs"] >> k & 1) != s:
                    err = (f"FIR sample {i} lane {k}: model {want} sat {int(s)}, "
                           f"read {fs[k][i]} sat {beats[i]['fs'] >> k & 1}")
                    break
            if err:
                break
            for c in range(4):
                a, b = rot[(ph, c)]
                (yi, si), (yq, sq) = rot_model(fs[2 * c][i - D_PHS], fs[2 * c + 1][i - D_PHS], a, b)
                for k, y, s in ((2 * c, yi, si), (2 * c + 1, yq, sq)):
                    if ps[k][i] != y or bool(beats[i]["ps"] >> k & 1) != s:
                        err = (f"PHASE sample {i} lane {k}: model {y} sat {int(s)}, "
                               f"read {ps[k][i]} sat {beats[i]['ps'] >> k & 1}")
                    nclamp[k] += s
                if err:
                    break
            if err:
                break
        clamped[ph] = nclamp
        report(f"model{ph}", err is None and len(idx) > 6000,
               err or f"{len(idx)} samples x 8 lanes, FIR and PHASE data and sat bits as the model")

    # ------------------------------------------------------------ gain
    idx = span(3)
    fir_cl = [sum(1 for i in idx if beats[i]["fs"] >> k & 1) for k in (2, 3)]
    fir_rail = all(fs[k][i] in (MAXV, MINV) for k in (2, 3) for i in idx if beats[i]["fs"] >> k & 1)
    phs_cl = [sum(1 for i in idx if beats[i]["ps"] >> k & 1) for k in range(8)]
    phs_rail = all(ps[k][i] in (MAXV, MINV) for k in range(8) for i in idx if beats[i]["ps"] >> k & 1)
    want_phs = [0, 1, 4, 5, 6, 7]       # ch0 (a = -1: -32768 -> +32767), ch2, ch3
    ok = (all(fir_cl) and fir_rail and phs_rail and all(phs_cl[k] for k in want_phs)
          and not any(beats[i]["fs"] & 0b11110011 for i in idx))
    report("gain", ok, f"FIR lanes 2, 3 clamped {fir_cl} times; PHASE lanes 0-7 {phs_cl}; "
           "every clamp at +32767 or -32768 with its sat bit")

    # ------------------------------------------------------------ crpa
    err = None
    for i, b in enumerate(beats):
        if b["f"] != b["cf"] or b["p"] != b["cp"]:
            k = next(k for k in range(8) if b["f"][k] != b["cf"][k] or b["p"][k] != b["cp"][k])
            err = (f"clock {i} phase {b['ph']} lane {k}: FIR {b['f'][k]} vs CRPA {b['cf'][k]}, "
                   f"PHASE {b['p'][k]} vs CRPA {b['cp'][k]}")
            break
    report("crpa", err is None and n_all > 20000,
           err or f"{n_all} clocks: FIR and PHASE data equal CRPA's source on all 8 lanes")

    print(f"RESULT: {'PASS' if fails == 0 else 'FAIL'}")
    return 0 if fails == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
