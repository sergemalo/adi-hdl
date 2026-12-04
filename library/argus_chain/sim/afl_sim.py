#!/usr/bin/env python3
"""ARGUS-118, ARGUS-119, rung D.4: check tb_argus_flags' record (stdlib only).

    afl_sim.py check DIR

DIR holds lines.txt from the bench. Every check prints
"check NAME PASS|FAIL detail"; the last line is "RESULT: PASS" or
"RESULT: FAIL". Exit 0 on PASS, 1 on FAIL, 3 on a usage error.

The model is written from the register map (RnP docs/spec/argus-flags.md)
and Serge's decisions of 2026-12-03, not from the RTL:
  sticky   an event sets its bit; the bit stays 1 until a write clears it
  W1C      a write clears exactly the bits written 1 (RX_SAT, TX_SAT [15:0]);
           a 1 in any of RX_CLIP [7:0] clears every clip flag and count;
           a 1 in TX_CHK_CTRL [0] sends one clear pulse to the checker,
           with TX_CHK_LENGTH as written before that write;
           any other write changes nothing
  PENDING  a clear is confirmed by the first read of its PENDING bit that
           starts after the write ended and reads 0. After that, a read never
           shows an event from before the write began, and shows every event
           from after the confirmation
  latency  an event (or a checker word) shows within LAT ns; reads closer to
           an event than that, or to a clear in flight, are not judged
  counts   rx_shift_clip's: one per valid beat at a rail, zeroed by the clear
           pulse (the rail on that beat not counted); read between the count
           LAT ns before the read and the count at the read; exact when quiet
  stall    with tx_clk stopped, a TX clear stays pending

Checks:
  regs   ID AFLG, SCRATCH and TX_CHK_LENGTH read what was written, every
         register 0 after reset, unmapped offsets and TX_CHK_CTRL read 0
  pulse  every bit read 1 after its event (one clock of its own domain), and
         0 when never set
  clear  bits read 0 after their clear, events just before the write
         included; every clear confirmed; events just after kept (pulse)
  w1c    bits survive writes of 0 and writes that do not name them; clear
         pulses only from clearing writes, at least one for each
  clip   flags and counts as the model, quiet and live
  txchk  the 15 TX_CHK status words read the checker's words
  txlen  each tx_chk_clear pulse carries the TX_CHK_LENGTH written before
         its TX_CHK_CTRL write, not one written after (tx_clk stopped: the
         pulse comes after a later LENGTH write)
  stall  TX_PENDING [1:0] read 1 while tx_clk is stopped, and fall after
  end    every register 0 after the final clears
"""

import sys
from bisect import bisect_left, bisect_right

LAT = 3000.0          # ns
JUST = 40.0           # ns: "just before" a write, "just after" a confirmation
A = dict(ID=0x000, SCRATCH=0x004, RX_SAT=0x008, RX_CLIP=0x00C, RX_PEND=0x030,
         TX_SAT=0x034, TX_PEND=0x038, TX_CTRL=0x040, TX_LEN=0x044, TX_LEN_HI=0x048)
CNT0, CHK0, NCHK = 0x010, 0x04C, 15
SAT = {0: (A["RX_SAT"], A["RX_PEND"]), 1: (A["TX_SAT"], A["TX_PEND"])}
INF = float("inf")


def parse(d):
    ev = {0: {b: [] for b in range(16)}, 1: {b: [] for b in range(16)}}
    rails, wr, rd, words, xs, gates, phases = [], [], [], [], {0: [], 1: []}, [], []
    xlen = {}
    phase = 0
    with open(f"{d}/lines.txt") as fh:
        for line in fh:
            p = line.split()
            if p[0] == "P":
                phase = int(p[1])
            elif p[0] == "E":
                ev[int(p[2])][int(p[3])].append(float(p[1]))
            elif p[0] == "K":
                rails.append((float(p[1]), int(p[2], 16)))
            elif p[0] in "WR":
                rec = dict(t0=float(p[1]), t1=float(p[2]), a=int(p[3], 16), v=int(p[4], 16), ph=phase)
                (wr if p[0] == "W" else rd).append(rec)
            elif p[0] == "S":
                words.append((float(p[1]), [int(x, 16) for x in p[2:2 + NCHK]]))
            elif p[0] == "X":
                xs[int(p[2])].append(float(p[1]))
                if len(p) > 3:
                    xlen[float(p[1])] = int(p[3], 16)
            elif p[0] == "G":
                gates.append((float(p[1]), int(p[2])))
    for dom in ev.values():
        for b in dom:
            dom[b].sort()
    rails.sort()
    return ev, rails, wr, rd, words, xs, gates, xlen


def any_in(ts, lo, hi, lo_open=True):
    """an element of sorted ts in (lo, hi] (or [lo, hi])"""
    i = bisect_right(ts, lo) if lo_open else bisect_left(ts, lo)
    return i < len(ts) and ts[i] <= hi


def confirm(rd, pend_addr, bit, after):
    """t1 of the first read of pend_addr starting after `after` with bit 0"""
    for r in rd:
        if r["a"] == pend_addr and r["t0"] > after and not (r["v"] >> bit & 1):
            return r["t1"]
    return INF


def main(argv):
    if len(argv) != 2 or argv[0] != "check":
        print(__doc__)
        return 3
    ev, rails, wr, rd, words, xs, gates, xlen = parse(argv[1])
    fails = 0

    def report(name, ok, detail):
        nonlocal fails
        print(f"check {name:<5} {'PASS' if ok else 'FAIL'} {detail}")
        fails += not ok

    # ------------------------------------------------------------ regs
    bad = []
    p1 = [r for r in rd if r["ph"] == 1]
    rw = (A["SCRATCH"], A["TX_LEN"], A["TX_LEN_HI"])
    for r in [r for r in rd if r["ph"] == 1 or r["a"] in rw]:
        prev = [w for w in wr if w["a"] == r["a"] and w["t1"] < r["t0"]]
        want = 0x41464C47 if r["a"] == A["ID"] else prev[-1]["v"] if r["a"] in rw and prev else 0
        if r["v"] != want:
            bad.append(f"{r['a']:03x}={r['v']:08x} (want {want:08x})")
    bad += [f"TX_CHK_CTRL read {r['v']:x}" for r in rd if r["a"] == A["TX_CTRL"] and r["v"]]
    unm = [r for r in rd if r["a"] in (0x03C, 0x088, 0x100, 0xFFFC)]
    nlen = sum(1 for r in rd if r["a"] in rw[1:])
    report("regs", not bad and len(p1) > 40 and len(unm) == 4 and nlen >= 12,
           "; ".join(bad[:4]) or f"{len(p1)} reads: ID AFLG, SCRATCH, every register 0 after "
           f"reset; 0x03c, 0x088, 0x100, 0xfffc and TX_CHK_CTRL read 0; {nlen} reads of "
           "TX_CHK_LENGTH return the last write")

    # ------------------------------------------------------------ sticky sat bits
    res = {c: [0, []] for c in ("pulse", "clear", "w1c")}   # judged, errors
    cover = dict(just_before=0, just_after=0, skipped=0)
    unconfirmed = []
    for dom, (reg, pend) in SAT.items():
        writes = [w for w in wr if w["a"] == reg]
        clears = {b: [] for b in range(16)}
        for w in writes:
            m = w["v"] & 0xFFFF
            if m:
                c = confirm(rd, pend, 0, w["t1"])
                if c == INF:
                    unconfirmed.append(f"dom {dom} write {w['v']:x} at {w['t0']}")
                for b in range(16):
                    if m >> b & 1:
                        clears[b].append((w["t0"], c))
        for r in (r for r in rd if r["a"] == reg):
            for b in range(16):
                ts = ev[dom][b]
                if any(s < r["t1"] and c >= r["t0"] for s, c in clears[b]):
                    cover["skipped"] += 1           # a clear of b in flight
                    continue
                done = [(s, c) for s, c in clears[b] if c < r["t0"]]
                s0, c0 = done[-1] if done else (-INF, -INF)
                got = r["v"] >> b & 1
                if any_in(ts, s0, c0, lo_open=False):
                    cover["skipped"] += 1           # an event while the clear crossed
                    continue
                old = [t for t in ts if c0 < t <= r["t0"] - LAT]
                if old:
                    want = 1
                    held = [w for w in writes if old[0] < w["t0"] < r["t0"] and not (w["v"] >> b & 1)]
                    cat = "w1c" if held else "pulse"
                elif any_in(ts, r["t0"] - LAT, r["t1"]):
                    cover["skipped"] += 1           # an event too recent to judge
                    continue
                else:
                    want = 0
                    before = [t for t in ts if t < s0]
                    cat = "clear" if before else "pulse"
                    if before and s0 - before[-1] <= JUST:
                        cover["just_before"] += 1
                if want == 1 and any(c0 < t <= c0 + JUST for t in ts):
                    cover["just_after"] += 1
                res[cat][0] += 1
                if got != want:
                    res[cat][1].append(f"{'RX' if dom == 0 else 'TX'}_SAT bit {b} read {got} "
                                       f"at {r['t0']:.0f} ns, want {want}")

    # ------------------------------------------------------------ clear pulses
    xbad, xn = [], 0
    for dom, reg, pend, bit, mask in ((0, A["RX_CLIP"], A["RX_PEND"], 1, 0xFF),
                                      (1, A["TX_CTRL"], A["TX_PEND"], 1, 0x1)):
        wins = []
        for w in (w for w in wr if w["a"] == reg and w["v"] & mask):
            c = confirm(rd, pend, bit, w["t1"])
            if c == INF:
                unconfirmed.append(f"{'RX_CLIP' if dom == 0 else 'TX_CHK_CTRL'} write at {w['t0']}")
            wins.append((w["t0"], c))
            if not any(w["t0"] <= x <= c for x in xs[dom]):
                xbad.append(f"{'RX_CLIP' if dom == 0 else 'TX_CHK_CTRL'} write {w['v']:x} at "
                            f"{w['t0']:.0f} ns: no clear pulse")
        for x in xs[dom]:
            xn += 1
            if not any(s <= x <= c for s, c in wins):
                xbad.append(f"{'rx_clip_clear' if dom == 0 else 'tx_chk_clear'} at {x:.0f} ns "
                            "with no clearing write")
    res["w1c"][1] += xbad

    for cat, extra in (("pulse", ""), ("clear", ""), ("w1c", f"; {xn} clear pulses, each from a clearing write")):
        n, errs = res[cat]
        cov = dict(pulse=cover["just_after"], clear=cover["just_before"], w1c=xn)[cat]
        ok = not errs and n > 50 and cov > 4 and not (cat == "clear" and unconfirmed)
        detail = "; ".join((errs + (unconfirmed if cat == "clear" else []))[:3])
        if not detail:
            detail = {"pulse": f"{n} bit reads; {cover['just_after']} events just after a "
                               "confirmation kept",
                      "clear": f"{n} bit reads after their clear; {cover['just_before']} with the "
                               "event just before the write; every clear confirmed",
                      "w1c": f"{n} bit reads after writes that did not name them"}[cat] + extra
        if cat == "pulse":
            detail += f" ({cover['skipped']} bit reads in a crossing window, not judged)"
        if errs:
            detail = f"{len(errs)} wrong: " + detail
        report(cat, ok, detail)

    # ------------------------------------------------------------ clip
    rt = [t for t, _ in rails]
    clip_conf = [(w["t0"], confirm(rd, A["RX_PEND"], 1, w["t1"]))
                 for w in wr if w["a"] == A["RX_CLIP"] and w["v"] & 0xFF]
    x0 = xs[0]

    def count(lane, frm, to):
        i, j = bisect_right(rt, frm), bisect_right(rt, to)
        return sum(1 for t, m in rails[i:j] if m >> lane & 1)

    cbad, exact, ranged, nz = [], 0, 0, 0
    for r in rd:
        is_cnt = CNT0 <= r["a"] < CNT0 + 32
        if not (is_cnt or r["a"] == A["RX_CLIP"]):
            continue
        done = [x for x in x0 if any(s <= x <= c and c < r["t0"] for s, c in clip_conf)]
        tx = done[-1] if done else -INF
        if any(tx < x < r["t1"] for x in x0):
            continue                                # a clear in flight
        lanes = [(r["a"] - CNT0) // 4] if is_cnt else range(8)
        for k in lanes:
            lo = count(k, tx, r["t0"] - LAT) if r["t0"] - LAT > tx else 0
            hi = count(k, tx, r["t1"])
            if is_cnt:
                got = r["v"]
                ok = lo <= got <= hi
                exact += lo == hi
                ranged += lo != hi
                nz += got > 0
            else:
                got = r["v"] >> k & 1
                ok = (lo == 0 or got == 1) and (hi > 0 or got == 0)
            if not ok:
                cbad.append(f"{'count' if is_cnt else 'flag'} lane {k} read {got} at {r['t0']:.0f} ns, "
                            f"model {lo}..{hi}")
    report("clip", not cbad and exact > 50 and ranged > 20 and nz > 30,
           "; ".join(cbad[:3]) or f"{exact} count reads exact (quiet), {ranged} within the model's "
           f"range (live), {nz} nonzero; flags agree")

    # ------------------------------------------------------------ txchk
    tbad, tn = [], 0
    st = [t for t, _ in words]
    for r in rd:
        if not CHK0 <= r["a"] < CHK0 + 4 * NCHK:
            continue
        i = bisect_right(st, r["t0"] - LAT) - 1
        if any_in(st, r["t0"] - LAT, r["t1"]):
            continue
        want = words[i][1][(r["a"] - CHK0) // 4] if i >= 0 else 0
        tn += 1
        if r["v"] != want:
            tbad.append(f"{r['a']:03x} read {r['v']:08x}, want {want:08x}")
    report("txchk", not tbad and tn >= 75,
           "; ".join(tbad[:3]) or f"{tn} reads of the 15 TX_CHK status words equal the checker's words")

    # ------------------------------------------------------------ txlen
    lbad, ln, after = [], 0, 0
    arms = [w for w in wr if w["a"] == A["TX_CTRL"] and w["v"] & 1]
    for x in xs[1]:
        w = max((a for a in arms if a["t0"] <= x), key=lambda a: a["t0"], default=None)
        if w is None or x not in xlen:
            lbad.append(f"tx_chk_clear at {x:.0f} ns: no arm or no length recorded")
            continue
        lo = [v for v in wr if v["a"] == A["TX_LEN"] and v["t1"] < w["t0"]]
        hi = [v for v in wr if v["a"] == A["TX_LEN_HI"] and v["t1"] < w["t0"]]
        want = (lo[-1]["v"] if lo else 0) | (hi[-1]["v"] if hi else 0) << 32
        after += any(w["t1"] < v["t0"] and v["t1"] < x for v in wr if v["a"] == A["TX_LEN"])
        ln += 1
        if xlen[x] != want:
            lbad.append(f"tx_chk_clear at {x:.0f} ns carries {xlen[x]:x}, want {want:x}")
    report("txlen", not lbad and ln >= 7 and after >= 1,
           "; ".join(lbad[:3]) or f"{ln} arms, each with the LENGTH written before it; "
           f"{after} with a LENGTH write between the arm and its pulse, not taken")

    # ------------------------------------------------------------ stall
    (g0, _), (g1, _) = gates[0], gates[1]
    first = min(w["t1"] for w in wr if g0 < w["t0"] < g1)
    during = [r for r in rd if r["a"] == A["TX_PEND"] and first < r["t0"] and r["t1"] < g1]
    after = [r for r in rd if r["a"] == A["TX_PEND"] and r["t0"] > g1]
    ok = len(during) >= 15 and all(r["v"] & 3 == 3 for r in during) and \
        any(r["v"] & 3 == 0 for r in after)
    report("stall", ok, f"{len(during)} reads of TX_PENDING over {(g1 - g0) / 1000:.1f} us with "
           f"tx_clk stopped: {sorted({r['v'] & 3 for r in during})} (want [3]); "
           f"{'falls' if any(r['v'] & 3 == 0 for r in after) else 'never falls'} once it runs")

    # ------------------------------------------------------------ end
    last = rd[-13:]
    report("end", len(last) == 13 and all(r["v"] == 0 for r in last),
           "every register 0 after the final clears" if all(r["v"] == 0 for r in last)
           else "; ".join(f"{r['a']:03x}={r['v']:x}" for r in last if r["v"]))

    print(f"RESULT: {'PASS' if fails == 0 else 'FAIL'}")
    return 0 if fails == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
