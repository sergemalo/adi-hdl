#!/usr/bin/env python3
"""ARGUS-93: input lanes and the independent check of the xsim bench of
argus_spectrum (rungs S3 and S5). Needs numpy (the RnP venv).

    top_sim.py gen   DIR     # DIR/params.txt -> DIR/lanes.hex
    top_sim.py check DIR     # params.txt, lanes.hex, out.hex, win.hex, pend.txt, run.log

params.txt: LOG2N, M, LCLK_PS, OFFB, TICK_CYCLES, TICKS, MODE (normal,
clk_stop or gap). The oracle rebuilds every packet from lanes.hex alone:

  - lane sample g of RX is the bus word's [11:0] (sign-extended), of TX its
    [15:4]; both << 4 to 16 bits, as spec 3.1 says;
  - a set of side s starts at its header's stamp g0: CH0 and CH1 (chip A)
    are samples g0 .. g0+N-1; CH2 and CH3 (chip B) are the same, minus one
    when chip B's valid comes after chip A's (OFFB > 0). That is
    util_wfifo's rule: chip A's strobe takes chip B's latest sample.

A packet's place in the stream the block produced is its index in out.hex
plus its header's packets_dropped (the packets dropped before it): from it
come its side, channel and sequence number, and its FFT input in win.hex.

Checks:
  packets   whole packets only; per tick an RX set then a TX set, each CH0 to
            CH3; sequence +1 per set of each side; packets_dropped 0 (gap:
            never decreasing, and above 0 at the end); one stamp per set;
            trailer fields; reserved words 0
  win       the FFT core's input equals the oracle's windowed samples, bit
            for bit, for every packet
  bins      every bin's error below ERR_DB under the strongest bin, as in
            spectrum_sim.py
  flags     header word 7 is 0 (no FFT error, no CH0 FIFO overflow)
  ticks     TICKS RX sets and TICKS TX sets, ticks_missed 0. clk_stop: one
            tick missed or more, sets + missed = TICKS. gap: the last packet
            is the stream's 8 x TICKS-th, ticks_missed 0
  duration  one duration per set, within [(N-1) Ts, (N+1) Ts + 64 + 8 l_clk]
            clocks (Ts: clocks per sample, from the bench's l_clk period
            rounded to 1 ps per half period). clk_stop: exactly one set above
  status    the status registers read at the end (status.txt), against the
            bench and the packets: version and magic; ticks; ticks_missed and
            packets_dropped as the ports; starts issued = start events
            received = captures begun = done events issued = received =
            sets (seq_rx + seq_tx, seq_rx = seq_tx = ticks - missed); frames
            into the core = out of it = 4 x sets = packets sent + dropped;
            packets sent = whole packets in out.hex; everything idle; the
            cycle, strobe and chip B valid counters within a few clocks of
            the bench's (the snapshot crosses two clocks)
Exit 0 if all hold (RESULT: PASS), 1 otherwise (RESULT: FAIL).
"""

import math
import sys

import numpy as np

from spectrum_sim import SYNC, SEND, ERR_DB, FLOOR_DBFS, window, windowed, pack, unpack, read_hex

CLK_NS = 4.0


def params(d):
    p = {}
    with open(d + "/params.txt") as f:
        for line in f:
            if "=" in line:
                k, v = line.strip().split("=", 1)
                p[k] = v
    for k in ("LOG2N", "M", "OFFB", "TICK_CYCLES", "TICKS"):
        p[k] = int(p[k])
    p["LCLK_PS"] = float(p["LCLK_PS"])
    return p


def lanes_12(p, seed=93):
    """8 lanes x M complex 12-bit samples: a tone between bins, plus noise."""
    n, m = 1 << p["LOG2N"], p["M"]
    rng = np.random.default_rng(seed)
    g = np.arange(m)
    out = []
    for lane in range(8):
        k = n / 8 + 37 * lane + 0.31
        z = 1500 * np.exp(2j * np.pi * k * g / n + 1j * lane) + 40 * (rng.standard_normal(m) + 1j * rng.standard_normal(m))
        q = lambda v: np.clip(np.round(v), -2048, 2047).astype(np.int64)
        out.append(q(z.real) + 1j * q(z.imag))
    return out


def gen(d):
    p = params(d)
    rng = np.random.default_rng(7)
    with open(d + "/lanes.hex", "w") as f:
        for lane, z in enumerate(lanes_12(p)):
            re, im = z.real.astype(np.int64), z.imag.astype(np.int64)
            if lane < 4:     # RX: 12 bits, sign-extended to 16
                i16, q16 = re & 0xFFFF, im & 0xFFFF
            else:            # TX: bits [15:4], random [3:0]
                i16 = ((re << 4) | rng.integers(0, 16, len(re))) & 0xFFFF
                q16 = ((im << 4) | rng.integers(0, 16, len(im))) & 0xFFFF
            for a, b in zip(i16, q16):
                f.write("%08x\n" % (int(b) << 16 | int(a)))


def check(d):
    p = params(d)
    log2n = p["LOG2N"]
    n, pw = 1 << log2n, (1 << log2n) + 16
    clk_stop = p.get("MODE") == "clk_stop"
    gap = p.get("MODE") == "gap"
    lanes = lanes_12(p)
    w = window(log2n)
    results = []

    def report(name, ok, detail):
        results.append(ok)
        print("check %-8s %s  %s" % (name, "ok  " if ok else "FAIL", detail))

    out = read_hex(d + "/out.hex")
    npk, rest = divmod(len(out), pw)
    pk = [out[i * pw:(i + 1) * pw] for i in range(npk)]

    # packets
    problems = []
    if rest:
        problems.append("%d words after the last whole packet" % rest)
    pos = []                      # each packet's place in the block's stream
    by_set = {}                   # set index: (side, stamp, duration)
    dropped = 0
    for i, q in enumerate(pk):
        h, t = q[:8], q[8 + n:]
        side, ch = h[1] >> 8 & 1, h[1] >> 9 & 3
        if h[0] != SYNC or h[1] & 0xFF != 1 or h[1] >> 11 & 0x1F != log2n or h[1] >> 16:
            problems.append("packet %d: header 0x%08X 0x%08X" % (i, h[0], h[1]))
            break
        if h[3] < dropped or (h[3] != 0 and not gap):
            problems.append("packet %d: packets_dropped %d (before: %d)" % (i, h[3], dropped))
        dropped = int(h[3])
        k = i + dropped
        pos.append(k)
        want_side, want_ch, want_seq = (k // 4) % 2, k % 4, k // 8
        if side != want_side or ch != want_ch:
            problems.append("packet %d: side %d channel %d, expected %d and %d" % (i, side, ch, want_side, want_ch))
        if h[2] != want_seq:
            problems.append("packet %d: sequence %d, expected %d" % (i, h[2], want_seq))
        stamp = int(h[4]) | int(h[5]) << 32
        if t[0] != SEND or t[1] > 31 or t[2] != h[2] or any(t[4:]):
            problems.append("packet %d: trailer %s" % (i, " ".join("%08X" % v for v in t)))
        this = (side, stamp, int(t[3]))
        if by_set.setdefault(k // 4, this) != this:
            problems.append("packet %d: stamp or duration differs within its set" % i)
    if npk == 0:
        problems.append("no packet")
    if not gap and npk % 8:
        problems.append("%d packets: not whole RX and TX sets" % npk)
    if gap and dropped == 0:
        problems.append("no packet dropped: the gap dropped nothing")
    sets = [by_set[k] for k in sorted(by_set)]
    report("packets", not problems, "; ".join(problems[:3]) or
           "%d packets, %d sets, every field as expected%s" % (npk, len(sets), ", %d dropped" % dropped if gap else ""))

    # win and bins: rebuild each packet's samples
    win = read_hex(d + "/win.hex")
    shift_b = 1 if p["OFFB"] > 0 else 0
    bad_win, bin_problems, worst = [], [], -999.0
    for i, q in enumerate(pk[:len(pos)]):
        side, ch = int(q[1]) >> 8 & 1, int(q[1]) >> 9 & 3
        g0 = (int(q[4]) | int(q[5]) << 32) - (shift_b if ch >= 2 else 0)
        z = lanes[4 * side + ch]
        if g0 < 0 or g0 + n > len(z):
            bad_win.append("packet %d: stamp out of the lanes" % i)
            continue
        x = z[g0:g0 + n] * 16
        xw = windowed(x, w)
        got = win[pos[i] * n:(pos[i] + 1) * n]
        want = pack(xw)
        if len(got) != n or np.any(got != want):
            nbad = n if len(got) != n else int(np.sum(got != want))
            bad_win.append("packet %d (side %d CH%d): %d of %d samples differ" % (i, side, ch, nbad, n))
            continue
        if int(q[9 + n]) > 31:        # not a trailer: the packets check says why
            bin_problems.append("packet %d: no exponent where the trailer should be" % i)
            continue
        hw = unpack(q[8:8 + n]) * 2.0 ** int(q[9 + n])
        ref = np.fft.fft(xw)
        limit = max(np.max(np.abs(ref)) * 10 ** (ERR_DB / 20), 32767 * n / 2 * 10 ** (FLOOR_DBFS / 20))
        margin = 20 * np.log10(np.max(np.abs(hw - ref)) / limit)
        worst = max(worst, margin)
        if margin > 0:
            bin_problems.append("packet %d: error %.1f dB over the limit" % (i, margin))
    report("win", not bad_win and npk > 0, "; ".join(bad_win[:3]) or
           "%d packets, every core input sample as the oracle's" % npk)
    report("bins", not bin_problems and npk > 0, "; ".join(bin_problems[:3]) or
           "worst error %.1f dB under its limit" % -worst)

    # flags
    flags = sorted({int(q[7]) for q in pk})
    report("flags", flags in ([0], []) and npk > 0, "header word 7 values: %s" % flags)

    # ticks
    tb = ""
    with open(d + "/run.log") as f:
        for line in f:
            if line.startswith("TB:") and "ticks_missed" in line:
                tb = line
    missed = int(tb.split("ticks_missed")[1].split(",")[0]) if tb else -1
    n_rx = sum(1 for s in sets if s[0] == 0)
    n_tx = sum(1 for s in sets if s[0] == 1)
    if gap:
        ok = missed == 0 and pos != [] and pos[-1] + 1 == 8 * p["TICKS"]
    elif clk_stop:
        ok = missed >= 1 and n_rx + missed == p["TICKS"] and n_tx == n_rx
    else:
        ok = missed == 0 and n_rx == p["TICKS"] and n_tx == p["TICKS"]
    report("ticks", ok, "%d RX sets, %d TX sets, ticks_missed %d, %d ticks%s" % (
        n_rx, n_tx, missed, p["TICKS"], ", last packet at place %d" % pos[-1] if gap and pos else ""))

    # duration. The bench's l_clk half period is rounded to its 1 ps
    # precision, half away from zero as Verilog does (4.069 ns runs at
    # 4.070): over 64K samples the difference is 65 clocks, so the window
    # uses the period the bench really runs.
    lclk_ns = 2 * math.floor(p["LCLK_PS"] / 2 + 0.5) / 1000.0
    ts = 4 * lclk_ns / CLK_NS
    lo, hi = (n - 1) * ts, (n + 1) * ts + 64 + 8 * lclk_ns / CLK_NS
    durs = [s[2] for s in sets]
    long_ = [x for x in durs if x > hi]
    ok_range = all(lo <= x <= hi for x in durs if x <= hi)
    ok = ok_range and (len(long_) == 1 if clk_stop else not long_) and durs != []
    report("duration", ok, "durations %s clocks, window [%.0f, %.0f]" % (durs, lo, hi))

    # status
    st, sent = {}, None
    try:
        for line in open(d + "/status.txt"):
            f = line.split()
            if f[0] == "sent":
                sent = int(f[1])
            else:
                st[int(f[0])] = (int(f[1]), int(f[2]))
    except (OSError, ValueError, IndexError):
        st = {}
    sp_ = []
    if not st:
        sp_.append("no status.txt")
    else:
        v = lambda w: st.get(w, (None, None))[0]
        dropped_port = int(tb.split("packets_dropped")[1].split(",")[0]) if tb else -1
        sets_done = v(0x17) + v(0x18)
        want = [("version", v(0x00), 0x00010000), ("magic", v(0x03), 0x53505354),
                ("ticks", v(0x13), p["TICKS"]), ("ticks_missed", v(0x14), missed),
                ("packets_dropped", v(0x19), dropped_port),
                ("seq_rx", v(0x17), p["TICKS"] - max(missed, 0)), ("seq_tx", v(0x18), v(0x17)),
                ("starts issued", v(0x15), sets_done), ("starts received", v(0x26), sets_done),
                ("captures begun", v(0x28), sets_done), ("dones issued", v(0x27), sets_done),
                ("dones received", v(0x16), sets_done),
                ("frames in", v(0x1B), 4 * sets_done), ("frames out", v(0x1C), 4 * sets_done),
                ("sent + dropped", v(0x1A) + v(0x19), v(0x1C)), ("packets sent", v(0x1A), npk),
                ("sequencer", v(0x10) & 7, 0), ("fft_idle", v(0x10) >> 19 & 1, 1),
                ("packetizer", v(0x11) & 7, 0), ("armed, active", v(0x20) & 3, 0)]
        for name, got, exp in want:
            if got != exp:
                sp_.append("%s %s, expected %s" % (name, got, exp))
        if sent is not None and "BLOCK_WORDS" not in p and sent != pw * npk:
            sp_.append("bench words %d, %d packets" % (sent, npk))
        for w, name, tol in ((0x12, "clk cycles", 200), (0x21, "l_clk cycles", 64),
                             (0x22, "RX strobes", 16), (0x23, "TX strobes", 16),
                             (0x24, "chip B RX valids", 16), (0x25, "chip B TX valids", 16)):
            got, ref = st.get(w, (None, None))
            if got is None or not 0 <= ref - got <= tol:
                sp_.append("%s %s, bench %s" % (name, got, ref))
    report("status", not sp_, "; ".join(sp_[:4]) or
           "%d words: counts as the bench's and the packets'" % len(st))

    # info: the timeline
    try:
        ends = [int(l) for l in open(d + "/pend.txt") if l.strip()]
        tick = p["TICK_CYCLES"]
        per_tick = {}
        for e in ends:
            per_tick.setdefault(e // tick, []).append(e % tick)
        span = max(max(v) for v in per_tick.values()) if per_tick else 0
        print("info  last packet of a tick at most %.3f ms after it (timer period %.3f ms)"
              % (span * CLK_NS / 1e6, tick * CLK_NS / 1e6))
    except (OSError, ValueError):
        pass

    print("RESULT: %s" % ("PASS" if all(results) else "FAIL"))
    return 0 if all(results) else 1


if __name__ == "__main__":
    cmd, d = sys.argv[1], sys.argv[2]
    sys.exit((gen(d) or 0) if cmd == "gen" else check(d))
