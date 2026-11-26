#!/usr/bin/env python3
"""Quarter-wave table of the periodic Hann window for argus_spectrum_fft.v
(ARGUS-93): T[m] = round(65536 * (0.5 - 0.5 cos(2 pi m / N))), m = 0 ..
N/4 - 1, one 4-digit hex word per line ($readmemh). Standard library only.

    python3 hann_table.py 16 > hann_q16.mem
"""
import math
import sys


def table(log2n):
    n = 1 << log2n
    return [math.floor(65536 * (0.5 - 0.5 * math.cos(2 * math.pi * m / n)) + 0.5)
            for m in range(n // 4)]


if __name__ == "__main__":
    for v in table(int(sys.argv[1])):
        print("%04x" % v)
