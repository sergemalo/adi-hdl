#!/usr/bin/env python3
"""ARGUS-119, rung D.5: stimulus and checks for tb_tx_pattern_check.

    tpc_sim.py gen ROW DIR [--rnp PATH]    write DIR/stim.mem and DIR/row.json
    tpc_sim.py check DIR [--rnp PATH]      check DIR/rec.txt
    tpc_sim.py rows                        list the rows

--rnp: the RnP repository (default: ../../../../RnP from this file). The
pattern and the pass rules come from its rnp/txpattern.py, the one source of
the pattern (stdlib only).

check prints "check NAME PASS|FAIL detail" per check, then "RESULT: PASS" or
"RESULT: FAIL". Exit 0 on PASS, 1 on FAIL, 3 on a usage error.

Checks:
  model    the checker's 15 status words equal a model of RnP
           docs/spec/tx-pattern.md run on the recorded strobes (what
           util_rfifo actually delivered, lane by lane)
  verdict  txpattern.check_status() on the status, against the mapping the
           host asked for and N, gives the row's expected verdict
  fault    (fault rows) the status shows the injected fault where the
           injection puts it: first mismatch (lane, frame, expected, read)
           computed from the injection alone, or the STATE field it must set
  cover    (some rows) the recording holds what the row claims to test:
           the replay junk, the 32-frame run from a frame-0 word, routed
           data on lanes not played (subset rows)
"""

import json
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
N_DEF = 400
PREROLL = 40          # zero frames: a pre-roll's worth for the bench
TAIL = 400            # divclk after the DMA stops: the stop sequence
IDENT = (0, 1, 2, 3)

# name: row parameters (defaults below). Faults land on the pattern frames.
ROWS = {
    # clean: each must pass
    "clean":          {},
    "no_preroll":     {"preroll": 0},
    "junk_recording": {"junk": "random"},
    "junk_frame0":    {"junk": "frame0"},
    "replay_start":   {"prev": True},
    "dup_map":        {"mapping": (1, 0, 2, 1)},
    "wrap":           {"n": 70000},
    # faults: each must fail, where the injection puts it
    "lost":           {"fault": ("lost", 200)},
    "repeated":       {"fault": ("repeated", 200)},
    "misroute_i":     {"fault": ("misroute_i", 150)},
    "misroute_q":     {"fault": ("misroute_q", 150)},
    "wrong_map":      {"fault": ("wrong_map", 0), "mapping": (1, 0, 2, 3), "requested": IDENT},
    "stall16":        {"fault": ("stall", 200)},
    "underflow_end":  {"fault": ("underflow_end", 0)},
    "chipb_offset":   {"fault": ("chipb_offset", 0), "boff": 1},
    "early_fault":    {"fault": ("lost", 10)},
}
# every subset of 1 to 3 TX channels, played file channels 0, 1, 2 in order:
# subset_x1x3 plays file channel 0 on CH1 and 1 on CH3
for _m in range(1, 15):
    _played = [k for k in range(4) if _m >> k & 1]
    ROWS["subset_" + "".join(str(k) if _m >> k & 1 else "x" for k in range(4))] = {
        "mapping": tuple(_played.index(k) if k in _played else None for k in range(4))}
DEFAULTS = {"mapping": IDENT, "n": N_DEF, "preroll": PREROLL, "junk": None, "prev": False,
            "fault": None, "boff": 0, "requested": None}

OP_D, OP_S, OP_E, OP_A, OP_Q = 1, 2, 3, 4, 5


def load_tp(argv):
    rnp = os.path.normpath(os.path.join(HERE, "..", "..", "..", "..", "RnP"))
    if "--rnp" in argv:
        rnp = argv[argv.index("--rnp") + 1]
    sys.path.insert(0, rnp)
    from rnp import txpattern
    return txpattern


def row_params(name):
    p = dict(DEFAULTS)
    p.update(ROWS[name])
    if p["requested"] is None:
        p["requested"] = p["mapping"]
    p["expect"] = "fail" if p["fault"] else "pass"
    return p


# ------------------------------------------------------------------ gen

def gen(tp, name, d):
    p = row_params(name)
    mapping, n = p["mapping"], p["n"]
    lanes = [l for k in range(4) if mapping[k] is not None for l in (2 * k, 2 * k + 1)]
    mask = sum(1 << l for l in lanes)

    def pat(m, mp=mapping):
        w = {}
        for k in range(4):
            if mp[k] is not None:
                w[2 * k], w[2 * k + 1] = tp.frame(m, mp[k])
        return w

    zero = {l: 0 for l in lanes}
    items = []                       # ("F", {lane: value}) or (op, arg)
    if p["prev"]:                    # a previous play whose tail holds frame 65536
        items += [(OP_E, mask)] + [("F", pat(m)) for m in range(65500, 65548)]
        items += [(OP_S, 100), (OP_E, 0), (OP_S, 50)]
    items += [(OP_A, n), (OP_E, mask)]
    if p["junk"] == "random":
        rnd = random.Random(name)
        items += [("F", {l: rnd.randrange(65536) for l in lanes}) for _ in range(40)]
    elif p["junk"] == "frame0":      # util_rfifo's 32-word cycle over frame 3 * 65536
        items += [("F", pat(3 * 65536 + j)) for _ in range(3) for j in range(32)]
    items += [("F", dict(zero)) for _ in range(p["preroll"])]

    frames = [pat(m) for m in range(n)]
    fault = None
    kind, at = p["fault"] if p["fault"] else (None, 0)
    c0, c1 = mapping[0], mapping[1]
    stall_at = None
    if kind == "lost":
        del frames[at]
        fault = {"lane": 0, "frame": at, "exp": tp.frame(at, c0)[0], "read": tp.frame(at + 1, c0)[0]}
        if at <= tp.CONFIRM:
            fault = {"locked": [0, 0, 0, 0]}
    elif kind == "repeated":
        frames.insert(at + 1, dict(frames[at]))
        fault = {"lane": 0, "frame": at + 1, "exp": tp.frame(at + 1, c0)[0], "read": tp.frame(at, c0)[0]}
    elif kind == "misroute_i":
        for m in range(at, at + 10):
            frames[m][0] = frames[m][2]
        fault = {"lane": 0, "frame": at, "exp": tp.frame(at, c0)[0], "read": tp.frame(at, c1)[0]}
    elif kind == "misroute_q":
        for m in range(at, at + 10):
            frames[m][3] = frames[m][1]
        fault = {"lane": 3, "frame": at, "exp": tp.frame(at, c1)[1], "read": tp.frame(at, c0)[1]}
    elif kind == "wrong_map":
        fault = {"c": list(mapping), "mismatches": 0}
    elif kind == "stall":
        stall_at = at
        fault = {"lane": 0, "frame_min": at, "frame_max": at + 64, "age": 32}
    elif kind == "underflow_end":
        frames = frames[:n - 5]
        fault = {"lane": 0, "frame": n - 5}
    elif kind == "chipb_offset":
        fault = {"locks_differ": 1}
    for m, w in enumerate(frames):
        if m == stall_at:
            items.append((OP_S, 16))
        items.append(("F", w))
    items.append((OP_Q, TAIL))

    # pack: the enabled lanes' samples, lane order, frame after frame, 8 per beat
    words, samples = [], []

    def flush(op):
        if samples:
            if len(samples) % 8:
                if op == OP_S:
                    raise SystemExit(f"{name}: a stall inside a beat")
                samples.extend([0] * (8 - len(samples) % 8))
            for b in range(0, len(samples), 8):
                beat = 0
                for j, v in enumerate(samples[b:b + 8]):
                    beat |= (v & 0xFFFF) << (16 * j)
                words.append(OP_D << 128 | beat)
            samples.clear()

    for it in items:
        if it[0] == "F":
            samples.extend(it[1][l] for l in lanes)
        else:
            flush(it[0])
            words.append(it[0] << 128 | it[1])
    if len(words) > (1 << 17):
        raise SystemExit(f"{name}: {len(words)} commands, more than the bench holds")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "stim.mem"), "w") as fh:
        fh.writelines(f"{w:033x}\n" for w in words)
    meta = dict(name=name, mapping=list(mapping), requested=list(p["requested"]), n=n,
                expect=p["expect"], fault=fault, junk=p["junk"], prev=p["prev"], boff=p["boff"])
    with open(os.path.join(d, "row.json"), "w") as fh:
        json.dump(meta, fh)


# ------------------------------------------------------------------ check

def parse(d):
    arms, strobes, z = [], [], None
    with open(os.path.join(d, "rec.txt")) as fh:
        for line in fh:
            p = line.split()
            if p[0] == "A":
                arms.append((int(p[1]), int(p[2])))
            elif p[0] == "V":
                strobes.append((int(p[1]), int(p[2]), int(p[3]), int(p[4], 16),
                                [int(x, 16) for x in p[5:13]]))
            elif p[0] == "Z":
                z = [int(x, 16) for x in p[1:16]]
    return arms, strobes, z


def model(tp, arms, strobes):
    """docs/spec/tx-pattern.md sections 2-4, on what util_rfifo delivered.
    An arm at edge ta resets everything; strobes taken at ta - 1 and ta are
    lost to it (the checker's one-stage pipeline)."""
    def fresh():
        return dict(ch=[dict(st="search", c=0, cand=0, frames=0) for _ in range(4)],
                    mm=0, first=None, locks=set(), n=0)
    s = fresh()
    ai, ta = 0, None
    for t, va, vb, en, d in strobes:
        while ai < len(arms) and arms[ai][0] <= t + 1:     # an arm at ta hits strobes >= ta - 1
            ta = arms[ai][0]
            s = fresh()
            s["n"] = arms[ai][1]
            ai += 1
        if ta is not None and t in (ta - 1, ta):
            continue
        for k in range(4):
            if not (va if k < 2 else vb) or not (en >> 2 * k & 1 and en >> (2 * k + 1) & 1):
                continue
            i, q = d[2 * k], d[2 * k + 1]
            ch = s["ch"][k]
            if ch["st"] in ("search", "confirm"):
                if ch["st"] == "confirm" and (i, q) == tp.frame(ch["cand"], ch["c"]):
                    ch["cand"] += 1
                    if ch["cand"] == tp.CONFIRM + 1:
                        ch["frames"] = tp.CONFIRM + 1
                        ch["st"] = "done" if ch["frames"] >= s["n"] else "locked"
                        s["locks"].add(t)
                else:
                    c = tp.is_frame0(i, q)
                    if c is None:
                        ch["st"] = "search"
                    else:
                        ch.update(st="confirm", c=c, cand=1)
            elif ch["st"] == "locked":
                m = ch["frames"]
                ei, eq = tp.frame(m, ch["c"])
                for lane, got, exp in ((2 * k, i, ei), (2 * k + 1, q, eq)):
                    if got != exp:
                        s["mm"] += 1
                        if s["first"] is None:
                            s["first"] = (lane, m, exp, got)
                ch["frames"] += 1
                if ch["frames"] >= s["n"]:
                    ch["st"] = "done"
    st = 0
    for k, ch in enumerate(s["ch"]):
        locked = ch["st"] in ("locked", "done")
        st |= locked << k | (ch["st"] == "done") << (4 + k)
        if locked:
            st |= ch["c"] << (8 + 2 * k)
    st |= (len(s["locks"]) > 1) << 16 | (s["first"] is not None) << 31
    lane, fr, ex, rd = s["first"] or (0, 0, 0, 0)
    w = [st, min(s["mm"], 2**32 - 1), lane, fr & 0xFFFFFFFF, fr >> 32, ex, rd]
    for ch in s["ch"]:
        w += [ch["frames"] & 0xFFFFFFFF, ch["frames"] >> 32]
    return w


NAMES = ["STATE", "MISMATCHES", "FIRST_LANE", "FIRST_FRAME_LO", "FIRST_FRAME_HI",
         "FIRST_EXPECTED", "FIRST_READ"] + [f"FRAMES_CH{k}_{h}" for k in range(4) for h in ("LO", "HI")]


def runs_from_frame0(tp, strobes, t0, k, c):
    """Lengths of runs of consecutive frames of c on channel k after t0, each
    starting at a frame-0 word."""
    runs, cur, nxt = [], 0, None
    for t, va, vb, en, d in strobes:
        if t <= t0 or not (va if k < 2 else vb):
            continue
        w = (d[2 * k], d[2 * k + 1])
        if nxt is not None and w == tp.frame(nxt, c):
            cur += 1
            nxt += 1
            continue
        if cur:
            runs.append(cur)
        cur, nxt = (1, 1) if tp.is_frame0(*w) == c else (0, None)
    if cur:
        runs.append(cur)
    return runs


def check(tp, d):
    meta = json.load(open(os.path.join(d, "row.json")))
    arms, strobes, z = parse(d)
    out = []

    def report(name, ok, detail):
        out.append(ok)
        print(f"check {name:<8} {'PASS' if ok else 'FAIL'} {detail}")

    if z is None or not arms:
        report("model", False, "no status dump or no arm in rec.txt")
        print("RESULT: FAIL")
        return 1
    want = model(tp, arms, strobes)
    diff = [f"{NAMES[i]} {z[i]:x} (model {want[i]:x})" for i in range(15) if z[i] != want[i]]
    report("model", not diff, "; ".join(diff[:4]) or "15 words as the model")

    st = tp.decode_status(z)
    verdict, bad = tp.check_status(st, meta["requested"], meta["n"])
    report("verdict", verdict == meta["expect"],
           f"{verdict} (expected {meta['expect']})" + (f": {bad[0]}" if bad else ""))

    f = meta["fault"]
    if f is not None:
        got = dict(lane=st["first_lane"], frame=st["first_frame"], exp=st["first_expected"],
                   read=st["first_read"])
        if "c" in f:
            ok = st["c"] == f["c"] and st["mismatches"] == f["mismatches"]
            detail = f"c {st['c']} (injected {f['c']}), {st['mismatches']} mismatches"
        elif "locks_differ" in f:
            ok = st["locks_differ"] == bool(f["locks_differ"])
            detail = f"locks_differ {int(st['locks_differ'])}"
        elif "locked" in f:
            ok = [int(x) for x in st["locked"]] == f["locked"]
            detail = f"locked {[int(x) for x in st['locked']]}, frames {st['frames']}"
        elif "age" in f:
            c0 = meta["mapping"][0]
            fr = got["frame"]
            ok = (st["mismatch_seen"] and got["lane"] == f["lane"]
                  and f["frame_min"] <= fr <= f["frame_max"]
                  and got["read"] == tp.frame(fr - f["age"], c0)[0])
            detail = f"{tp.first_mismatch(st)}; frame {fr - f['age']}'s I is 0x{tp.frame(max(fr - f['age'], 0), c0)[0]:04x}"
        else:
            keys = [k for k in ("lane", "frame", "exp", "read") if k in f]
            ok = st["mismatch_seen"] and all(got[k] == f[k] for k in keys)
            detail = f"{tp.first_mismatch(st) or 'no mismatch'}; injected " + \
                     ", ".join(f"{k} {f[k]:#x}" if k in ('exp', 'read') else f"{k} {f[k]}" for k in keys)
        report("fault", ok, detail)

    ta = arms[-1][0]
    after = [s for s in strobes if s[0] > ta]
    played = [k for k in range(4) if meta["mapping"][k] is not None]
    if meta["junk"] == "frame0":
        runs = runs_from_frame0(tp, strobes, ta, 0, meta["mapping"][0])
        report("cover", tp.CONFIRM in runs and max(runs) >= meta["n"],
               f"CH0 runs from a frame-0 word: {sorted(set(runs))}")
    if meta["junk"] == "random":
        k = played[0]
        first0 = next((i for i, s in enumerate(after)
                       if tp.is_frame0(s[4][2 * k], s[4][2 * k + 1]) is not None), len(after))
        nz = sum(1 for s in after[:first0] if s[4][2 * k] or s[4][2 * k + 1])
        report("cover", nz >= 20, f"{nz} non-zero junk strobes on CH{k} before frame 0")
    if meta["prev"]:                 # the previous tail: frames 65516..65547 in util_rfifo
        k = played[0]
        old = sum(1 for s in after if s[3] >> 2 * k & 3 == 3
                  and (tp.decode(s[4][2 * k], s[4][2 * k + 1]) or (0, 0))[1] >= 65500)
        report("cover", old > 0, f"{old} strobes on CH{k} replay the previous play after the arm")
    if any(m is None for m in meta["mapping"]):
        un = [l for k in range(4) if meta["mapping"][k] is None for l in (2 * k, 2 * k + 1)]
        nz = sum(1 for s in after if any(s[4][l] for l in un))
        report("cover", nz > 0, f"{nz} strobes with data on the lanes not played {un}")

    print(f"RESULT: {'PASS' if all(out) else 'FAIL'}")
    return 0 if all(out) else 1


def main(argv):
    if len(argv) >= 2 and argv[1] == "rows":
        for r in ROWS:
            print(r, row_params(r)["expect"])
        return 0
    if len(argv) >= 4 and argv[1] == "gen" and argv[2] in ROWS:
        gen(load_tp(argv), argv[2], argv[3])
        return 0
    if len(argv) >= 3 and argv[1] == "check":
        return check(load_tp(argv), argv[2])
    print(__doc__)
    return 3


if __name__ == "__main__":
    sys.exit(main(sys.argv))
