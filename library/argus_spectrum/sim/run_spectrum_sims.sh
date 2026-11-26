#!/usr/bin/env bash
# ARGUS-93: xsim ladder S0-S2 of argus_spectrum_fft (window, FFT,
# packetizer). Each row: a build of tb_argus_spectrum_fft.v, then the
# independent numpy check (spectrum_sim.py); the expected verdict; the
# verdict; for a negative control, the check that must fail.
#
#   ./run_spectrum_sims.sh [--1k-only] [PYTHON]
#     Vivado 2026.1; PYTHON with numpy, default ~/w/RnP/venv-3.13/bin/python.
#     --1k-only skips the 64K row (about 45 minutes); the rest takes minutes.
#
# Exit 0 only if every expectation holds. Work files stay in the printed
# temp directory.
set -u
cd "$(dirname "$0")"
SIM="$PWD"
LIBD="$(cd .. && pwd)"
ONLY1K=0
if [ "${1:-}" = "--1k-only" ]; then ONLY1K=1; shift; fi
PY="${1:-$HOME/w/RnP/venv-3.13/bin/python}"
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
"$PY" -c "import numpy" 2>/dev/null || { echo "no numpy in $PY"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null

W="$(mktemp -d -t argus_spectrum.XXXXXX)"
echo "work: $W"
fail=0

# The window tables must be what the generator gives.
for l in 10 16; do
  if ! python3 "$LIBD/hann_table.py" $l | cmp -s - "$LIBD/hann_q$l.mem"; then
    echo "hann_q$l.mem differs from hann_table.py $l"; fail=1; fi
done

ip() {      # ip NAME LOG2N [ROUNDING]: the core's simulation model
  local d="$W/ip$1"
  mkdir -p "$d"
  ( cd "$d" && vivado -mode batch -nojournal -nolog -source "$SIM/xfft_sim.tcl" \
      -tclargs "$2" "$LIBD/argus_spectrum_xfft_ip.tcl" ${3:-} >gen.log 2>&1 ) \
    || { echo "IP generation failed (see $d/gen.log)"; exit 2; }
  grep -o -- "-L [a-z0-9_]*" "$d/export/argus_spectrum_xfft/xsim/argus_spectrum_xfft.sh" | tr '\n' ' ' >"$d/libs"
}

row() {     # row NAME IP LOG2N EXPECT DEFINES [CHECK THAT MUST FAIL]
  local name="$1" ipn="$2" l="$3" expect="$4" defs="$5" mustfail="${6:-}" d got note def_args=()
  d="$W/$name"; mkdir -p "$d"
  for x in $defs; do def_args+=(-d "$x"); done
  "$PY" -B "$SIM/spectrum_sim.py" gen "$l" "$d"
  # shellcheck disable=SC2046
  if ! ( cd "$d" && xvhdl --relax "$W/ip$ipn/ip/argus_spectrum_xfft/sim/argus_spectrum_xfft.vhd" >xvhdl.log 2>&1 \
         && xvlog -d LOG2N="$l" -d WIN_FILE="\"$LIBD/hann_q$l.mem\"" "${def_args[@]}" \
              "$LIBD/argus_spectrum_fft.v" "$SIM/tb_argus_spectrum_fft.v" >xvlog.log 2>&1 \
         && xelab --relax $(cat "$W/ip$ipn/libs") -L xil_defaultlib tb_argus_spectrum_fft -s s >xelab.log 2>&1 \
         && xsim s -R >run.log 2>&1 ); then
    echo "BUILD ERROR $name (see $d)"; fail=1; return
  fi
  "$PY" -B "$SIM/spectrum_sim.py" check "$l" "$d" >"$d/check.log" 2>&1
  if grep -q "RESULT: PASS" "$d/check.log"; then got=PASS; else got=FAIL; fi
  note="$(grep -m1 "^TB:" "$d/run.log" | cut -c5-80)"
  printf "%-26s %-6s %-6s %s\n" "$name" "$expect" "$got" "$note"
  [ "$got" = "$expect" ] || { fail=1; sed 's/^/    /' "$d/check.log"; }
  if [ -n "$mustfail" ] && ! grep -q "^check $mustfail *FAIL" "$d/check.log"; then
    echo "  ^ expected check '$mustfail' to fail"; fail=1; fi
}

ip 1k 10
ip 1k_trunc 10 truncation
printf "%-26s %-6s %-6s %s\n" run expect got note
# S0: negative controls first: each fault must be caught by its check.
row neg_iq_swap         1k       10 FAIL "FAULT_IQ_SWAP"                    win
row neg_no_window       1k       10 FAIL "ARGUS_SPECTRUM_FAULT_NO_WINDOW"   win
row neg_win_shift       1k       10 FAIL "ARGUS_SPECTRUM_FAULT_WIN_SHIFT"   win
row neg_drop_word       1k       10 FAIL "FAULT_DROP_WORD"                  packets
row neg_prev_exp        1k       10 FAIL "FAULT_PREV_EXP"                   status
row neg_bin_offset      1k       10 FAIL "ARGUS_SPECTRUM_FAULT_BIN_OFFSET"  bins
row neg_seq_repeat      1k       10 FAIL "ARGUS_SPECTRUM_FAULT_SEQ_REPEAT"  packets
row neg_truncation      1k_trunc 10 FAIL ""                                 bias
# S1, S2: clean, with input gaps, with output backpressure, both.
row n1k_clean           1k       10 PASS ""
row n1k_gaps            1k       10 PASS "GAPS"
row n1k_backpressure    1k       10 PASS "BACKPRESSURE"
row n1k_gaps_bp         1k       10 PASS "GAPS BACKPRESSURE"
# The real size, 64K points (long: about 45 minutes).
if [ "$ONLY1K" = 0 ]; then
  ip 64k 16
  row n64k_gaps_bp        64k      16 PASS "GAPS BACKPRESSURE"
fi

for d in "$W"/n[0-9]*/check.log; do echo "$(basename "$(dirname "$d")"): $(grep -E '^check bins|^info' "$d" | cut -c15- | tr '\n' ';')"; done
[ "$fail" = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit "$fail"
