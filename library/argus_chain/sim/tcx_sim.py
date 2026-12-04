#!/usr/bin/env python3
"""ARGUS-120, rungs D.6, D.7, D.8: checks for tb_tx_chain.

    tcx_sim.py check DIR      check DIR/rec.txt
    tcx_sim.py rows           list the rows: NAME ID PLUSARGS

check prints "check NAME PASS|FAIL detail" per check, then "RESULT: PASS" or
"RESULT: FAIL". Exit 0 on PASS, 1 on FAIL, 3 on a usage error. stdlib only.

The oracle knows each row's configuration (ROWS, mirrored in tb_tx_chain.v)
and models the chain from it, independently of the RTL: IQO replaces a lane
by its DC value when on; FIR lanes 2-7 multiply by their centre tap
(Q2.16, round half up, saturate to 16 bits; every other tap is 0), lanes 0
and 1 pass; PHASE gives I' = a*I - b*Q, Q' = b*I + a*Q (Q2.16, round half
up, saturate). The reference is what the chain was given: util_rfifo's
lanes at each strobe of their chip (R records).

Checks:
  chain  the chain's 16-bit output (axi_ad9361's dac_data_* and the TX
         spectrum tap) equals the model of its input, bit-exact, at one
         strobe shift for every channel of both chips (lane order, full
         scale, one latency), and that shift is CHAIN_SHIFT
  sat    FIR's and PHASE's saturation bits equal the model's clamps on every
         lane, sample by sample (a gain above 1 raises them; identity never)
  dac    the DAC input (dac_data taken on dac_valid) is the chain's output
         [15:4] on lanes on DMA and 0 on lanes on ZERO; every lane of both
         chips at one latency, DAC_LAT l_clk from util_rfifo's strobe
  mute   (mute rows) every lane on ZERO reads 0 at the DAC input on every
         dac_valid, though the chain's output there is not 0
  cover  the recording holds what the row claims: full-scale words on every
         lane, no underflow while recording, saturation where the row puts
         it, chip B's strobes on chip A's edge with the sync and 1, 2, 3 l_clk
         after it in the chipb rows
"""

import os
import sys

CENTER_ONE = 65536
G15 = 98304                    # 1.5 in Q2.16
C45 = 46341                    # cos 45 deg in Q2.16 (|a + jb| = 1.00000)

# Measured on the nominal chain (ARGUS-120, 2026-12-04); a change is a finding.
CHAIN_SHIFT = 20               # strobes, chain input record to output record:
                               # FIR 19 at identity, PHASE 1 (4 l_clk)
DAC_LAT = 89                   # l_clk from util_rfifo's strobe to the DAC input

DC = [0x7fff, 0x8000, 0x1234, 0xedcb, 0x7ff0, 0x800f, 0x0010, 0xfff0]


def row(name, rid, mute=0, iqo=False, taps=None, ph=None, nosync=False, boff=0, plus=""):
    t = [CENTER_ONE] * 8
    for lane, v in (taps or {}).items():
        t[lane] = v
    p = [(CENTER_ONE, 0)] * 4
    for ch, v in (ph or {}).items():
        p[ch] = v
    return dict(name=name, id=rid, mute=mute, iqo=iqo, taps=t, ph=p,
                nosync=nosync, boff=boff, plus=plus)


ROWS = [
    row("idle", 0),
    row("ident", 1),
    row("ident_tapm1", 1, plus="tapm1=1"),        # declared identity: a control
    row("iqo_dc", 2, iqo=True),
    row("fir_gain", 3, taps={3: G15, 6: G15}),
    row("phs_gain", 4, ph={2: (G15, 0)}),
    row("rot", 5, ph={1: (0, CENTER_ONE), 3: (C45, C45)}),
    # no sync to chip B: its strobes 1 l_clk after chip A's (its reset's
    # release), then 2 and 3 (its rate counter set once by the bench)
    row("chipb_late", 6, nosync=True, boff=1),
    row("chipb_2", 6, nosync=True, boff=2, plus="bkick=0"),
    row("chipb_3", 6, nosync=True, boff=3, plus="bkick=1"),
    row("mute_iqo", 7, mute=0b11001100, iqo=True),
    row("mute_chain", 8, mute=0b00110011,
        taps={k: G15 for k in range(2, 8)}, ph={c: (C45, C45) for c in range(4)}),
    row("mute_one", 9, mute=0b11000000, iqo=True),
]


def s16(v):
    return v - 0x10000 if v & 0x8000 else v


def s12(v):
    return v - 0x1000 if v & 0x800 else v


def clamp(v):
    if v > 32767:
        return 32767, 1
    if v < -32768:
        return -32768, 1
    return v, 0


def fir(cfg, lane, x):
    if lane < 2:
        return x, 0
    return clamp((cfg["taps"][lane] * x + 32768) >> 16)


def phase(cfg, ch, i, q):
    a, b = cfg["ph"][ch]
    io, isat = clamp((a * i - b * q + 32768) >> 16)
    qo, qsat = clamp((b * i + a * q + 32768) >> 16)
    return io, qo, isat, qsat


def model(cfg, lanes_in):
    """One strobe of one chip... of all 8 lanes: (fir out, fir sat, out, phase sat)."""
    x = [DC[k] if cfg["iqo"] else lanes_in[k] for k in range(8)]
    x = [s16(v & 0xffff) for v in x]
    fo, fs = zip(*[fir(cfg, k, x[k]) for k in range(8)])
    po, ps = [0] * 8, [0] * 8
    for ch in range(4):
        po[2 * ch], po[2 * ch + 1], ps[2 * ch], ps[2 * ch + 1] = \
            phase(cfg, ch, fo[2 * ch], fo[2 * ch + 1])
    return list(fo), list(fs), po, ps


def parse(path):
    hdr, R, D, unf = None, ([], []), ([], []), None
    with open(path) as fh:
        for line in fh:
            w = line.split()
            if not w:
                continue
            if w[0] == "H":
                hdr = dict(row=int(w[1]), mute=int(w[2], 16), nosync=int(w[3]), tapm1=int(w[4]),
                           bkick=int(w[5]))
            elif w[0] == "R":
                c, t = int(w[1]), int(w[2])
                v = [int(x, 16) for x in w[3:15]]
                R[c].append(dict(t=t, r=v[0:4], f=[s16(x) for x in v[4:8]],
                                 p=[s16(x) for x in v[8:12]],
                                 fs=int(w[15], 16), ps=int(w[16], 16)))
            elif w[0] == "D":
                c, t, d = int(w[1]), int(w[2]), int(w[3], 16)
                D[c].append(dict(t=t, d=[s12((d >> (12 * k)) & 0xfff) for k in range(4)]))
            elif w[0] == "U":
                unf = int(w[1])
    return hdr, R, D, unf


def find_shift(n, ok, lo=0, hi=64, margin=8):
    """The shifts k in [lo, hi] for which ok(s, k) holds for every s in
    [hi + margin, n - margin)."""
    return [k for k in range(lo, hi + 1)
            if all(ok(s, k) for s in range(hi + margin, n - margin))]


def check(d):
    hdr, R, D, unf = parse(os.path.join(d, "rec.txt"))
    out = []

    def report(name, ok, detail):
        out.append(ok)
        print(f"check {name:<6} {'PASS' if ok else 'FAIL'} {detail}")

    if hdr is None or not R[0] or not R[1] or not D[0] or not D[1]:
        report("record", False, "rec.txt incomplete")
        print("RESULT: FAIL")
        return 1
    plus = "-"
    if hdr["tapm1"]:
        plus = f"tapm1={hdr['tapm1']}"
    elif hdr["bkick"] >= 0:
        plus = f"bkick={hdr['bkick']}"
    cfg = [r for r in ROWS if r["id"] == hdr["row"] and (r["plus"] or "-") == plus][0]
    mute = cfg["mute"]
    n = min(len(R[0]), len(R[1]))

    # the model on each chip's strobes; chip c holds lanes 4c..4c+3 (CH 2c, 2c+1)
    def mod(c, s):
        lanes = [0] * 8
        lanes[4 * c:4 * c + 4] = R[c][s]["r"]
        fo, fs, po, ps = model(cfg, lanes)
        sl = slice(4 * c, 4 * c + 4)
        return fo[sl], fs[sl], po[sl], ps[sl]

    M = [[mod(c, s) for s in range(n)] for c in range(2)]

    # chain: per channel (an I, Q pair), the shift at which out[s] == model(in[s-k])
    shifts = {}
    for c in range(2):
        for j in range(2):                 # channel 2c + j: lanes 2j, 2j+1 of the chip
            ok = lambda s, k, c=c, j=j: (R[c][s]["p"][2 * j] == M[c][s - k][2][2 * j] and
                                         R[c][s]["p"][2 * j + 1] == M[c][s - k][2][2 * j + 1])
            shifts[2 * c + j] = find_shift(n, ok)
    ks = {tuple(v) for v in shifts.values()}
    dc = cfg["iqo"]
    if dc:
        # a DC input has no shift: every strobe must hold the model's value
        one = all(len(v) == 65 for v in shifts.values())
        k = None
        det = ("every lane holds its own DC value, bit-exact, at every strobe" if one else
               "shift per channel " + ", ".join(f"CH{ch} {len(v)} of 65" for ch, v in sorted(shifts.items())))
    else:
        one = len(ks) == 1 and len(next(iter(ks))) == 1
        k = next(iter(ks))[0] if one else None
        det = "shift per channel " + ", ".join(f"CH{ch} {v if v else 'none'}" for ch, v in sorted(shifts.items()))
    if one and not dc:
        det = f"every lane bit-exact at {k} strobes"
        if k != CHAIN_SHIFT:
            one = False
            det += f", want {CHAIN_SHIFT}"
    report("chain", one, det)

    # sat: FIR's bits ride with FIR's output, PHASE's with PHASE's
    if k is None and not dc:
        report("sat", False, "no chain shift to align on")
    else:
        kf = find_shift(n, lambda s, kk: all(R[c][s]["f"][l] == M[c][s - kk][0][l]
                                              for c in range(2) for l in range(4)))
        bad, seen = [], [0] * 16
        if dc:
            kf, k_ = [0], 0
        else:
            k_ = k
        if len(kf) != 1:
            bad.append(f"FIR output shift {kf}")
        else:
            for c in range(2):
                for s in range(70, n - 8):
                    for l in range(4):
                        lane = 4 * c + l
                        gf = (R[c][s]["fs"] >> l) & 1
                        gp = (R[c][s]["ps"] >> l) & 1
                        wf = M[c][s - kf[0]][1][l]
                        wp = M[c][s - k_][3][l]
                        seen[lane] += gf
                        seen[8 + lane] += gp
                        if gf != wf or gp != wp:
                            bad.append(f"lane {lane} strobe {s}: fir {gf} want {wf}, phase {gp} want {wp}")
        fl = [l for l in range(8) if seen[l]]
        pl = [l for l in range(8) if seen[8 + l]]
        report("sat", not bad, (bad[0] + f" ({len(bad)} wrong)") if bad
               else f"as modelled; FIR sat on lanes {fl or '-'}, PHASE sat on lanes {pl or '-'}")

    # dac: DAC input = muted ? 0 : out[15:4]; one latency in l_clk
    lat, bad = set(), []
    for c in range(2):
        nd = len(D[c])
        exp = [[0 if (mute >> (4 * c + l)) & 1 else (R[c][s]["p"][l] >> 4) for l in range(4)]
               for s in range(n)]
        offs = [o for o in range(-16, 17)
                if all(0 <= j + o < n and D[c][j]["d"] == exp[j + o] for j in range(70, nd - 70))]
        if dc:
            if len(offs) != 33:
                bad.append(f"chip {'AB'[c]}: the DAC input is not the DC values")
            continue
        if len(offs) != 1:
            bad.append(f"chip {'AB'[c]}: offsets {offs or 'none'}")
            continue
        o = offs[0]
        for j in range(70, nd - 70):
            src = j + o - (k if k is not None else 0)
            if 0 <= src < n:
                lat.add(D[c][j]["t"] - R[c][src]["t"])
    if dc:
        report("dac", not bad, bad[0] if bad else
               "every lane reads its DC value [15:4] (0 on ZERO lanes) at every dac_valid; "
               "no latency in a DC row")
    else:
        if not bad and k is None:
            bad.append("no chain shift")
        if not bad and len(lat) != 1:
            bad.append(f"latencies {sorted(lat)} l_clk")
        if not bad and next(iter(lat)) != DAC_LAT:
            bad.append(f"{next(iter(lat))} l_clk, want {DAC_LAT}")
        report("dac", not bad, bad[0] if bad else
               f"every lane at {next(iter(lat))} l_clk from util_rfifo's strobe")

    # mute
    if mute:
        nz, live = [], 0
        for c in range(2):
            for j, rec in enumerate(D[c]):
                for l in range(4):
                    if (mute >> (4 * c + l)) & 1 and rec["d"][l] != 0:
                        nz.append(f"lane {4 * c + l} dac_valid {j} reads {rec['d'][l]}")
            for s in range(n):
                for l in range(4):
                    if (mute >> (4 * c + l)) & 1 and R[c][s]["p"][l] >> 4 != 0:
                        live += 1
        lanes = [l for l in range(8) if (mute >> l) & 1]
        if nz:
            report("mute", False, nz[0] + f" ({len(nz)} non-zero)")
        else:
            report("mute", live > 0,
                   f"lanes {lanes} read 0 at every dac_valid; the chain gave them "
                   f"{live} non-zero samples" if live else "the chain gave the muted lanes only 0")

    # cover
    miss = []
    if unf != 0:
        miss.append(f"{unf} underflow cycles while recording")
    if not cfg["iqo"]:
        for c in range(2):
            for l in range(4):
                vals = {R[c][s]["r"][l] for s in range(n)}
                if not {0x7fff, 0x8000} <= vals:
                    miss.append(f"lane {4 * c + l} lacks a full-scale word")
    if cfg["name"] in ("fir_gain", "phs_gain", "rot"):
        fsl = {4 * c + l for c in range(2) for s in range(n) for l in range(4)
               if (R[c][s]["fs"] >> l) & 1}
        psl = {4 * c + l for c in range(2) for s in range(n) for l in range(4)
               if (R[c][s]["ps"] >> l) & 1}
        want = {"fir_gain": ({3, 6}, set()), "phs_gain": (set(), {4, 5}),
                "rot": (set(), {2, 6, 7})}[cfg["name"]]
        if (fsl, psl) != want:
            miss.append(f"sat on FIR lanes {sorted(fsl)}, PHASE lanes {sorted(psl)}; "
                        f"the row puts it on {sorted(want[0])}, {sorted(want[1])}")
    offs = {(R[1][s]["t"] - R[0][s]["t"]) % 4 for s in range(n)}
    if offs != {cfg["boff"]}:
        miss.append(f"chip B's strobes {sorted(offs)} l_clk after chip A's; the row puts "
                    f"them {cfg['boff']} after")
    report("cover", not miss, "; ".join(miss) if miss else
           f"{n} strobes per chip, chip B {sorted(offs)} l_clk after chip A")

    ok = all(out)
    print(f"RESULT: {'PASS' if ok else 'FAIL'}")
    return 0 if ok else 1


def main(argv):
    if len(argv) == 2 and argv[1] == "rows":
        for r in ROWS:
            print(r["name"], r["id"], r["plus"] or "-")
        return 0
    if len(argv) == 3 and argv[1] == "check":
        return check(argv[2])
    print(__doc__)
    return 3


if __name__ == "__main__":
    sys.exit(main(sys.argv))
