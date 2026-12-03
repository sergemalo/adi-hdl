#!/usr/bin/env python3
"""ARGUS-115, rung D.2: check tb_iq_override's records (stdlib only).

    iqo_sim.py check DIR [--neg-poly] [--neg-seed0] [--drop L:N] [--dup L:N]

DIR holds beats.txt and regs.txt from the bench. Every check prints
"check NAME PASS|FAIL detail"; the last line is "RESULT: PASS" or
"RESULT: FAIL". Exit 0 on PASS, 1 on FAIL, 3 on a usage error.

The LFSR model is written from the polynomial CRPA's comment names
(x^16 + x^14 + x^13 + x^11 + 1, Galois form, shifting right, maximal length),
not from the RTL: the tap mask is built from the exponents here, and the
model checks itself (65535 distinct states, then back to the seed) before
anything is compared.

Negative controls of the checker itself, on a nominal record:
  --neg-poly   the model uses x^16 + x^14 + x^13 + x^12 + 1 instead
  --neg-seed0  the model takes a zero seed as 0 instead of 1
  --drop L:N   lane L's sample N of phase 4 is removed (a lost sample)
  --dup L:N    lane L's sample N of phase 4 is repeated
"""

import sys

POLY = (16, 14, 13, 11, 0)
NEG_POLY = (16, 14, 13, 12, 0)
PERIOD = 65535
ID_VALUE = 0x49514338            # "IQC8"
CTRL, DC_BASE, SEED_BASE = 0x008, 0x040, 0x080
LFSR_PHASES = (4, 6)


def tap_mask(poly):
    """Right-shifting Galois LFSR: x^e (0 < e <= 16) taps bit e - 1."""
    m = 0
    for e in poly:
        if 0 < e <= 16:
            m |= 1 << (e - 1)
    return m


def step(s, mask):
    return (s >> 1) ^ mask if s & 1 else s >> 1


def sequence(seed, n, mask):
    out, s = [], seed
    for _ in range(n):
        out.append(s)
        s = step(s, mask)
    return out


def self_check(mask):
    """The model is a maximal-length LFSR: every non-zero state once."""
    seen, s = set(), 1
    for _ in range(PERIOD):
        if s in seen or s == 0:
            return False
        seen.add(s)
        s = step(s, mask)
    return s == 1 and len(seen) == PERIOD


def read(d):
    beats = {}
    with open(f"{d}/beats.txt") as f:
        for line in f:
            p = line.split()
            ph = int(p[1])
            v = [int(x, 16) for x in p[2:18]]
            beats.setdefault(ph, []).append((v[:8], v[8:]))
    regs = []
    with open(f"{d}/regs.txt") as f:
        for line in f:
            k, a, v = line.split()
            regs.append((k, int(a, 16), int(v, 16)))
    return beats, regs


def lane_err(name, lane, n, want, got):
    return f"{name}: lane {lane} sample {n}: expected {want:04x}, read {got:04x}"


class Checker:
    def __init__(self):
        self.fails = 0

    def report(self, name, ok, detail):
        print(f"check {name:<8} {'PASS' if ok else 'FAIL'} {detail}")
        if not ok:
            self.fails += 1


def main(argv):
    if len(argv) < 2 or argv[0] != "check":
        print(__doc__)
        return 3
    d, opts = argv[1], argv[2:]
    neg_poly = "--neg-poly" in opts
    neg_seed0 = "--neg-seed0" in opts
    mutate = []
    for flag in ("--drop", "--dup"):
        if flag in opts:
            lane, n = (int(x) for x in opts[opts.index(flag) + 1].split(":"))
            mutate.append((flag, lane, n))

    mask = tap_mask(NEG_POLY if neg_poly else POLY)
    c = Checker()
    c.report("model", neg_poly or self_check(mask),
             f"mask {mask:04x}" + ("" if neg_poly else ", 65535 distinct states, period 65535"))

    beats, regs = read(d)

    # ------------------------------------------------------------ registers
    reads = [(a, v) for k, a, v in regs if k == "R"]
    writes = {a: v for k, a, v in regs if k == "W" and a != CTRL}
    first = dict(reads[:22])
    bad = [f"{a:03x}={v:08x}" for a, v in first.items()
           if v != (ID_VALUE if a == 0 else 0)]
    c.report("reset", not bad and len(first) == 22,
             "ID 0x49514338, CTRL, DC, seeds and unmapped offsets read 0 after reset"
             + (f"; wrong: {bad}" if bad else ""))
    bad, wrote = [], {}
    for k, a, v in regs:
        if k == "W":
            wrote[a] = v & (0xFFFF if a >= DC_BASE else 0x7)
        elif a in wrote and v != wrote[a]:
            bad.append(f"{a:03x}: wrote {wrote[a]:x}, read {v:x}")
    last = dict(reads[-22:])
    c.report("readback", not bad and last.get(CTRL) == 0 and last.get(0) == ID_VALUE,
             "every write reads back; CTRL 0 at the end" + (f"; {bad[:3]}" if bad else ""))
    dc = [writes[DC_BASE + 4 * k] & 0xFFFF for k in range(8)]
    seeds_raw = [writes[SEED_BASE + 4 * k] & 0xFFFF for k in range(8)]
    seeds = [s if (s or neg_seed0) else 1 for s in seeds_raw]

    # ------------------------------------------------------------ passthrough
    for ph in (1, 7):
        b = beats.get(ph, [])
        err = next((lane_err("idle", l, n, i[l], o[l])
                    for n, (i, o) in enumerate(b) for l in range(8) if o[l] != i[l]), None)
        c.report(f"idle{ph}", err is None and len(b) >= 3000,
                 err or f"{len(b)} beats, 8 lanes, output = input bit for bit")

    # ------------------------------------------------------------ DC
    b = beats.get(2, [])
    err = next((lane_err("dc", l, n, dc[l], o[l])
                for n, (i, o) in enumerate(b) for l in range(8) if o[l] != dc[l]), None)
    moved = sum(1 for i, o in b if i != o)
    c.report("dc", err is None and len(b) >= 2000 and moved > 0,
             err or f"{len(b)} beats, each lane its own value: "
             + " ".join(f"{v:04x}" for v in dc))

    # ------------------------------------------------------------ hold
    for ph in (3, 5):
        b = beats.get(ph, [])
        err = next((lane_err("hold", l, n, seeds[l], o[l])
                    for n, (i, o) in enumerate(b) for l in range(8) if o[l] != seeds[l]), None)
        c.report(f"hold{ph}", err is None and len(b) >= 2000,
                 err or f"{len(b)} beats at the seeds (lane 0: seed 0 reads "
                 f"{seeds[0]:04x})")

    # ------------------------------------------------------------ LFSR
    for ph in LFSR_PHASES:
        b = beats.get(ph, [])
        lanes = [[o[l] for i, o in b] for l in range(8)]
        if ph == 4:
            for flag, lane, n in mutate:
                if flag == "--drop":
                    del lanes[lane][n]
                else:
                    lanes[lane].insert(n, lanes[lane][n])
        errs = []
        for l in range(8):
            got = lanes[l]
            want = sequence(seeds[l], len(got), mask)
            n = next((n for n in range(len(got)) if got[n] != want[n]), None)
            if n is not None:
                pos = {s: k for k, s in enumerate(sequence(seeds[l], PERIOD, mask))}
                at = pos.get(got[n])
                gap = "not in the sequence" if at is None else \
                    f"position {at}, a gap of {(at - n) % PERIOD} " \
                    f"(or {(at - n) % PERIOD - PERIOD})"
                errs.append(lane_err(f"lfsr{ph}", l, n, want[n], got[n]) + f": {gap}")
        need = PERIOD + 1 if ph == 4 else 2000
        full = ""
        if ph == 4 and not errs:
            short = [l for l in range(8) if set(lanes[l][:PERIOD]) != set(range(1, 65536))]
            if short:
                errs.append(f"lfsr4: lanes {short} do not cover 1..0xffff in one period")
            full = "; each lane covers every value 0x0001..0xffff in one period"
        ok = not errs and min(len(x) for x in lanes) >= need
        c.report(f"lfsr{ph}", ok,
                 "; ".join(errs[:8]) if errs else
                 f"{len(b)} beats, 8 lanes regenerated sample by sample from their seeds{full}")

    print(f"RESULT: {'PASS' if c.fails == 0 else 'FAIL'}")
    return 0 if c.fails == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
