#!/usr/bin/env python3
"""ARGUS-121, rung D.8 (RX): checks for tb_rx_chain.

    rxc_sim.py check DIR      check DIR/rec.txt
    rxc_sim.py rows           list the rows: NAME ID PLUSARGS

check prints "check NAME PASS|FAIL detail" per check, then "RESULT: PASS" or
"RESULT: FAIL". Exit 0 on PASS, 1 on FAIL, 3 on a usage error. stdlib only.

Nothing is written to IQO, FIR or PHASE: the chain must be passthrough of
the shifted sample, {adc[11:0], 4'b0}, on every lane (Arch section 10 item 4;
the shift, section 5). The reference is what the chain was given:
util_wfifo's lanes at each dout_valid_0 beat (R records), from the first.

Checks:
  chain  each lane's output equals its input's [11:0] << 4, bit-exact, at one
         beat shift for all 8 lanes (lane order, full scale, one latency),
         and that shift is CHAIN_SHIFT; no FIR or PHASE saturation bit, ever
  pack   util_cpack2's words, read as the DMA stores them (16-bit samples,
         enabled lanes in ascending order, then time), are the chain's
         output on the enabled lanes, beat after beat, with nothing lost,
         repeated or reordered
  clip   each lane's clip count equals the number of +2047 and -2048 in its
         12-bit input since reset, and its flag is set if and only if the
         count is not 0 (the clear is never pulsed)
  cover  the recording holds what the row claims: every lane carries +2047
         and -2048 (the chain's +32752 and -32768), and util_cpack2 packed
         at least 90 % of the recorded beats
"""

import os
import sys

# Measured on the nominal chain (ARGUS-121, 2026-12-05); a change is a finding.
CHAIN_SHIFT = 23               # beats: FIR 19 at identity, PHASE 4 (rung D.3)
NREC = 3000
XHEAD = 64                     # beats (and packed words) that may hold X


def row(name, rid, en, plus=""):
    return dict(name=name, id=rid, en=en, plus=plus)


ROWS = [
    row("idle", 0, 0xff),
    row("ch0_only", 1, 0x03),
    row("ch13", 2, 0xcc),
    row("ch012", 3, 0x3f),
]


def shl4(v):
    return (v & 0xfff) << 4


def hx(x):
    """A hex field, or None where xsim printed X or Z (the FIR's pipeline
    holds X until its first beats: no initial value in the RTL, 0 on the
    device)."""
    try:
        return int(x, 16)
    except ValueError:
        return None


def h4(v):
    return "x" if v is None else f"{v:04x}"


def parse(path):
    hdr, R, P, C = None, [], [], None
    with open(path) as fh:
        for line in fh:
            w = line.split()
            if not w:
                continue
            if w[0] == "H":
                hdr = dict(row=int(w[1]), en=int(w[2], 16))
            elif w[0] == "R":
                v = [hx(x) for x in w[1:17]]
                R.append(dict(i=v[0:8], o=v[8:16], fs=hx(w[17]), ps=hx(w[18])))
            elif w[0] == "P":
                P.append(hx(w[1]))
            elif w[0] == "C":
                C = dict(flag=int(w[1], 16), count=[int(x) for x in w[2:10]])
    return hdr, R, P, C


def find_shift(n, ok, lo=0, hi=64, margin=8):
    """The shifts k in [lo, hi] for which ok(s, k) holds for every s in
    [hi + margin, n - margin)."""
    return [k for k in range(lo, hi + 1)
            if all(ok(s, k) for s in range(hi + margin, n - margin))]


def check(d):
    hdr, R, P, C = parse(os.path.join(d, "rec.txt"))
    out = []

    def report(name, ok, detail):
        out.append(ok)
        print(f"check {name:<6} {'PASS' if ok else 'FAIL'} {detail}")

    if hdr is None or not R or C is None:
        report("record", False, "rec.txt incomplete")
        print("RESULT: FAIL")
        return 1
    cfg = [r for r in ROWS if r["id"] == hdr["row"]][0]
    en = cfg["en"]
    n = len(R)
    lanes = [k for k in range(8) if en >> k & 1]

    # chain
    shifts = [find_shift(n, lambda s, k, L=L: R[s]["o"][L] == shl4(R[s - k]["i"][L]))
              for L in range(8)]
    # saturation: none once the chain has filled (its first beats hold X)
    sat = [s for s in range(XHEAD, n) if R[s]["fs"] != 0 or R[s]["ps"] != 0]
    good = all(sh == [CHAIN_SHIFT] for sh in shifts) and not sat
    detail = f"every lane at shift {CHAIN_SHIFT} beats, bit-exact, no sat bit"
    if not good:
        detail = "shifts per lane " + " ".join(
            f"{L}:{','.join(map(str, sh)) or 'none'}" for L, sh in enumerate(shifts))
        if sat:
            detail += f"; sat bits not 0 on {len(sat)} beats, first beat {sat[0]}"
    report("chain", good, detail)

    # pack: the DMA's view of the enabled lanes
    # the words packed while the chain still held X are dropped, at most XHEAD
    head = 0
    while head < len(P) and P[head] is None:
        head += 1
    P = P[head:]
    E = [R[s]["o"][L] for s in range(n) for L in lanes]
    S = [None if w is None else w >> (16 * k) & 0xffff for w in P for k in range(8)]
    off = None
    if S:
        for o in range(0, min(len(E), 64 * len(lanes)) + 1):
            m = min(len(S), len(E) - o)
            if m > 0 and all(S[j] == E[o + j] for j in range(m)):
                off = o
                break
    beats = len(S) // len(lanes)
    if head > XHEAD:
        report("pack", False, f"{head} words with X at the start")
    elif off is None:
        bad = "no packed words" if not S else "the packed stream is not the chain's output"
        if S:
            e0 = [E[j] for j in range(min(8, len(E)))]
            bad += f" (first word {[h4(x) for x in S[:8]]}, chain {[h4(x) for x in e0]})"
        report("pack", False, bad)
    else:
        # the first word util_cpack2 wrote (X ones included) starts a frame
        start = off - 8 * head
        on_frame = start >= 0 and start % len(lanes) == 0
        report("pack", on_frame,
               f"{len(P)} words = {beats} beats of lanes {lanes}, from beat {off // len(lanes)}"
               + ("" if on_frame else f", first word at sample {start}: not on a frame"))

    # clip
    exp = [sum(1 for s in range(n) if R[s]["i"][L] & 0xfff in (0x7ff, 0x800)) for L in range(8)]
    flag_exp = sum(1 << L for L in range(8) if exp[L])
    good = C["count"] == exp and C["flag"] == flag_exp
    report("clip", good, f"counts {C['count']} flags {C['flag']:02x}"
           + ("" if good else f", expected {exp} {flag_exp:02x}"))

    # cover
    miss = []
    if n < NREC:
        miss.append(f"{n} beats recorded")
    for L in range(8):
        seen = {R[s]["o"][L] for s in range(n)}
        if not {0x7ff0, 0x8000} <= seen:
            miss.append(f"lane {L} lacks a rail at the output")
    if beats < 0.9 * n:
        miss.append(f"only {beats} of {n} beats packed")
    report("cover", not miss, "; ".join(miss) if miss else
           f"{n} beats, rails on every lane, {beats} beats packed")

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
