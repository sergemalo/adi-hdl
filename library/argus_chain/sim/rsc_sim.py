#!/usr/bin/env python3
"""ARGUS-116, rung D.1: check tb_rx_shift_clip's record (stdlib only).

    rsc_sim.py check DIR

DIR holds lines.txt from the bench. Every check prints
"check NAME PASS|FAIL detail"; the last line is "RESULT: PASS" or
"RESULT: FAIL". Exit 0 on PASS, 1 on FAIL, 3 on a usage error.

The model is written from the architecture (section 5) and Serge's decisions
of 2026-12-03, not from the RTL:
  shift  dout = the 12 low bits of din, times 16 (as a 16-bit word)
  rail   the 12 low bits, as a two's-complement number, are +2047 or -2048
  clip   on a valid beat at a rail: flag 1, count + 1 up to 2^32 - 1
  clear  flag 0 and count 0; a clip on the clear beat is not counted
"""

import sys

MAX = 0xFFFFFFFF


def s12(v):
    v &= 0xFFF
    return v - 4096 if v & 0x800 else v


def is_rail(word):
    return s12(word) in (2047, -2048)


def shifted(word):
    return (s12(word) * 16) & 0xFFFF


def parse(d):
    with open(f"{d}/lines.txt") as f:
        for line in f:
            p = line.split()
            if p[0] == "D":
                yield ("D", int(p[1]), int(p[2], 16))
                continue
            phase, valid, clear = int(p[1]), int(p[2]), int(p[3])
            v = [int(x, 16) for x in p[4:]]
            yield ("L", phase, valid, clear, v[0:8], v[8:16], v[16], v[17:25])


def main(argv):
    if len(argv) != 2 or argv[0] != "check":
        print(__doc__)
        return 3
    recs = list(parse(argv[1]))
    lines = [r for r in recs if r[0] == "L"]
    fails = 0

    def report(name, ok, detail):
        nonlocal fails
        print(f"check {name:<6} {'PASS' if ok else 'FAIL'} {detail}")
        fails += not ok

    # ------------------------------------------------------------ shift
    err = None
    for n, (_, ph, va, cl, din, dout, fl, cnt) in enumerate(lines):
        for k in range(8):
            if dout[k] != shifted(din[k]):
                err = (f"line {n} phase {ph} lane {k}: din {din[k]:04x}, "
                       f"expected {shifted(din[k]):04x}, read {dout[k]:04x}")
                break
        if err:
            break
    report("shift", err is None and len(lines) > 50000,
           err or f"{len(lines)} clocks, 8 lanes: dout = din[11:0] x 16 on every clock")

    # ------------------------------------------------------------ sweeps
    missing = []
    for ph, name, hi in ((1, "sign extension on", lambda c: 0xF if c & 0x800 else 0),
                         (2, "sign extension off", lambda c: 0)):
        for k in range(8):
            seen = {l[4][k] for l in lines if l[1] == ph and l[2]}
            want = {(hi(c) << 12) | c for c in range(4096)}
            if seen != want:
                missing.append(f"{name} lane {k}: {len(want - seen)} codes missing")
    his = {l[4][k] >> 12 for l in lines if l[1] == 3 for k in range(8)}
    report("sweep", not missing and len(his) == 16,
           "; ".join(missing) or "every lane every 12-bit code, sign extension on and off; "
           "random [15:12] takes all 16 values")

    # ------------------------------------------------------------ clip model
    flag, cnt = [0] * 8, [0] * 8
    err, n = None, 0
    seen = dict(clear_on_rail=0, rail_not_valid=0, counted=0, saturated=0, clears=0)
    for r in recs:
        if r[0] == "D":
            cnt[r[1]] = r[2]
            continue
        _, ph, va, cl, din, dout, fl, rc = r
        got_flag = [(fl >> k) & 1 for k in range(8)]
        if err is None and (got_flag != flag or rc != cnt):
            k = next(k for k in range(8) if got_flag[k] != flag[k] or rc[k] != cnt[k])
            err = (f"line {n} phase {ph} lane {k}: expected flag {flag[k]} count {cnt[k]:08x}, "
                   f"read flag {got_flag[k]} count {rc[k]:08x}")
        rails = [is_rail(w) for w in din]
        if cl:
            seen["clears"] += 1
            if va and any(rails):
                seen["clear_on_rail"] += 1
            flag, cnt = [0] * 8, [0] * 8
        else:
            for k in range(8):
                if rails[k] and va:
                    flag[k] = 1
                    if cnt[k] == MAX:
                        seen["saturated"] += 1
                    cnt[k] = min(cnt[k] + 1, MAX)
                    seen["counted"] += 1
                elif rails[k]:
                    seen["rail_not_valid"] += 1
        n += 1
    cover = all(seen[x] > 0 for x in seen)
    report("clip", err is None and cover,
           err or ("counts and flags as the model on every clock; "
                   + ", ".join(f"{k} {v}" for k, v in seen.items())))
    last = lines[-1]
    report("end", last[6] == 0 and all(c == 0 for c in last[7]),
           "flags and counts 0 after the last clear")
    print(f"RESULT: {'PASS' if fails == 0 else 'FAIL'}")
    return 0 if fails == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
