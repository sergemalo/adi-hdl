#!/usr/bin/env bash
# ARGUS-93: xsim ladder of the spectrum block.
#   S0-S2, S4: argus_spectrum_fft (window, FFT, packetizer), bench
#              tb_argus_spectrum_fft.v, check spectrum_sim.py
#   S3, S5:    argus_spectrum (capture, timer, sequencer, FFT block), bench
#              tb_argus_spectrum.v, check top_sim.py
#   S6:        the same with the real axi_dmac and a memory (DMAC)
#   status:    every top row also reads the status registers (spec 3.7)
# Each row: a build, then the independent numpy check; the expected verdict;
# the verdict; for a negative control, the check that must fail.
#
#   ./run_spectrum_sims.sh [--1k-only | --64k-only] [--fft-only | --top-only | --s6-only] [PYTHON]
#     Vivado 2026.1; PYTHON with numpy, default ~/w/RnP/venv-3.13/bin/python.
#     --1k-only skips the two 64K rows (about 45 minutes for the FFT block,
#     a few hours end to end); --64k-only runs only them.
#
# Exit 0 only if every expectation holds. Work files stay in the printed
# temp directory.
set -u
cd "$(dirname "$0")"
SIM="$PWD"
LIBD="$(cd .. && pwd)"
ONLY1K=0 ONLY64K=0 FFT=1 TOP=1 S6=1
while [ $# -gt 0 ] && [ "${1#--}" != "$1" ]; do
  case "$1" in
    --1k-only) ONLY1K=1 ;;
    --64k-only) ONLY64K=1 ;;
    --fft-only) TOP=0; S6=0 ;;
    --top-only) FFT=0; S6=0 ;;
    --s6-only) FFT=0; TOP=0; ONLY1K=1 ;;
    *) echo "unknown option $1"; exit 3 ;;
  esac
  shift
done
LIB="$(cd ../.. && pwd)"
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

trow() {    # trow NAME IP LOG2N LCLK_PS OFFB TICK_CYCLES TICKS MODE EXPECT DEFINES [CHECK THAT MUST FAIL]
  local name="$1" ipn="$2" l="$3" lclk="$4" offb="$5" tick="$6" ticks="$7" mode="$8" expect="$9" defs="${10}" mustfail="${11:-}"
  local d got note m def_args=()
  d="$W/$name"; mkdir -p "$d"
  for x in $defs; do def_args+=(-d "$x"); done
  m=$(python3 -c "print(int(($ticks + 1) * $tick * 4000 / (4 * $lclk)) + 200)")
  printf "LOG2N=%s\nM=%s\nLCLK_PS=%s\nOFFB=%s\nTICK_CYCLES=%s\nTICKS=%s\nMODE=%s\n" \
    "$l" "$m" "$lclk" "$offb" "$tick" "$ticks" "$mode" >"$d/params.txt"
  for x in $defs; do case "$x" in *=*) echo "$x" >>"$d/params.txt" ;; esac; done
  local dmac=()
  case " $defs " in *" DMAC "*)
    dmac=("$LIB"/axi_dmac/*.v "$LIB/common/ad_mem_asym.v") ;;
  esac
  ( cd "$SIM" && "$PY" -B top_sim.py gen "$d" )
  # shellcheck disable=SC2046
  if ! ( cd "$d" && xvhdl --relax "$W/ip$ipn/ip/argus_spectrum_xfft/sim/argus_spectrum_xfft.vhd" >xvhdl.log 2>&1 \
         && xvlog -d LOG2N="$l" -d WIN_FILE="\"$LIBD/hann_q$l.mem\"" -d M="$m" -d LCLK_PS="$lclk" \
              -d OFFB="$offb" -d TICK_CYCLES="$tick" -d TICKS="$ticks" "${def_args[@]}" \
              "$LIB/util_cdc/sync_bits.v" "$LIB/util_cdc/sync_event.v" "$LIB/util_cdc/sync_gray.v" \
              "$LIB/util_cdc/sync_data.v" "$LIB/common/up_axi.v" "$LIBD/argus_spectrum_status.v" \
              "$LIB/common/ad_mem.v" "$LIB/util_axis_fifo/util_axis_fifo_address_generator.v" \
              "$LIB/util_axis_fifo/util_axis_fifo.v" \
              "$LIBD/argus_spectrum_capture.v" "$LIBD/argus_spectrum_fft.v" "$LIBD/argus_spectrum.v" \
              "${dmac[@]}" "$SIM/tb_argus_spectrum.v" >xvlog.log 2>&1 \
         && xelab --relax $(cat "$W/ip$ipn/libs") -L xil_defaultlib tb_argus_spectrum -s s >xelab.log 2>&1 \
         && xsim s -R >run.log 2>&1 ); then
    echo "BUILD ERROR $name (see $d)"; fail=1; return
  fi
  ( cd "$SIM" && "$PY" -B top_sim.py check "$d" ) >"$d/check.log" 2>&1
  if grep -q "RESULT: PASS" "$d/check.log"; then got=PASS; else got=FAIL; fi
  note="$(grep -m1 "^TB:" "$d/run.log" | cut -c5-80)"
  printf "%-26s %-6s %-6s %s\n" "$name" "$expect" "$got" "$note"
  [ "$got" = "$expect" ] || { fail=1; sed 's/^/    /' "$d/check.log"; }
  if [ -n "$mustfail" ] && ! grep -q "^check $mustfail *FAIL" "$d/check.log"; then
    echo "  ^ expected check '$mustfail' to fail"; fail=1; fi
}

printf "%-26s %-6s %-6s %s\n" run expect got note
if [ "$ONLY64K" = 0 ]; then
ip 1k 10
if [ "$TOP" = 1 ]; then
# S3, S5 at 1K points. Fast: fs 61.44 MSPS (l_clk 245.76 MHz); slow: 3.072
# (12.288 MHz). Timer periods shortened to fit two sets.
#    name             ip  N  l_clk ps  offb tick   ticks mode     expect defines                          must fail
trow neg_ch_swap       1k 10 4069.0   0    100000 3     normal   FAIL "ARGUS_SPECTRUM_FAULT_CH_SWAP"     win
trow neg_ch_late       1k 10 4069.0   0    100000 3     normal   FAIL "ARGUS_SPECTRUM_FAULT_CH_LATE"     win
trow neg_side_swap     1k 10 4069.0   0    100000 3     normal   FAIL "ARGUS_SPECTRUM_FAULT_SIDE_SWAP"   win
trow neg_stamp_off     1k 10 4069.0   0    100000 3     normal   FAIL "ARGUS_SPECTRUM_FAULT_STAMP_OFF"   win
trow neg_tx_low_bits   1k 10 4069.0   0    100000 3     normal   FAIL "ARGUS_SPECTRUM_FAULT_TX_LOW_BITS" win
trow neg_dma_stall     1k 10 4069.0   0    100000 4     normal   FAIL "STALL"                            ticks
trow neg_ch0_ovf       1k 10 4069.0   0    100000 3     normal   FAIL "ARGUS_SPECTRUM_FAULT_CH0_STALL"   flags
trow neg_status        1k 10 4069.0   0    100000 3     normal   FAIL "ARGUS_SPECTRUM_FAULT_STATUS"      status
trow neg_cfg_in_reset  1k 10 4069.0   0    100000 3     normal   FAIL "ARGUS_SPECTRUM_FAULT_CFG_IN_RESET" packets
trow t_fast_off0       1k 10 4069.0   0    100000 3     normal   PASS ""
trow t_fast_off2       1k 10 4069.0   2    100000 3     normal   PASS ""
trow t_slow_off1       1k 10 81380.2  1    300000 2     normal   PASS ""
trow t_clk_stop        1k 10 4069.0   1    100000 4     clk_stop PASS "CLK_STOP"
fi
if [ "$S6" = 1 ]; then
# S6: the real axi_dmac. One set is 4 x 1040 words (4160); 1920 words is not
# a whole number of packets. gap: the driver submits nothing from clock
# 100,000 to 250,000 (a reader that falls behind).
#    name             ip  N  l_clk ps  offb tick   ticks mode     expect defines                          must fail
trow neg_s6_no_drop_rule 1k 10 4069.0 1   100000 4     gap      FAIL "DMAC BLOCK_WORDS=4160 GAP_FROM=100000 GAP_TO=250000 ARGUS_SPECTRUM_FAULT_NO_DROP_RULE" packets
trow neg_s6_unaligned  1k 10 4069.0   1    100000 4     gap      FAIL "DMAC BLOCK_WORDS=1920 GAP_FROM=100000 GAP_TO=250000" packets
trow s6_b2b            1k 10 4069.0   1    100000 3     normal   PASS "DMAC BLOCK_WORDS=4160"
trow s6_b2b_unaligned  1k 10 4069.0   1    100000 3     normal   PASS "DMAC BLOCK_WORDS=1920"
trow s6_gap            1k 10 4069.0   1    100000 4     gap      PASS "DMAC BLOCK_WORDS=4160 GAP_FROM=100000 GAP_TO=250000"
fi
if [ "$FFT" = 1 ]; then
ip 1k_trunc 10 truncation
# S0: negative controls first: each fault must be caught by its check.
row neg_iq_swap         1k       10 FAIL "FAULT_IQ_SWAP"                    win
row neg_no_window       1k       10 FAIL "ARGUS_SPECTRUM_FAULT_NO_WINDOW"   win
row neg_win_shift       1k       10 FAIL "ARGUS_SPECTRUM_FAULT_WIN_SHIFT"   win
row neg_drop_word       1k       10 FAIL "FAULT_DROP_WORD"                  packets
row neg_prev_exp        1k       10 FAIL "FAULT_PREV_EXP"                   status
row neg_bin_offset      1k       10 FAIL "ARGUS_SPECTRUM_FAULT_BIN_OFFSET"  bins
row neg_seq_repeat      1k       10 FAIL "ARGUS_SPECTRUM_FAULT_SEQ_REPEAT"  packets
row neg_truncation      1k_trunc 10 FAIL ""                                 bias
row neg_no_drop_rule    1k       10 FAIL "XFER ARGUS_SPECTRUM_FAULT_NO_DROP_RULE" packets
# S1, S2: clean, with input gaps, with output backpressure, both.
row n1k_clean           1k       10 PASS ""
row n1k_gaps            1k       10 PASS "GAPS"
row n1k_backpressure    1k       10 PASS "BACKPRESSURE"
row n1k_gaps_bp         1k       10 PASS "GAPS BACKPRESSURE"
# S4: the drop rule
row n1k_xfer            1k       10 PASS "XFER"
row n1k_xfer_gaps_bp    1k       10 PASS "XFER GAPS BACKPRESSURE"
fi
fi
# The real size, 64K points: the FFT block (about 45 minutes), then the
# whole block at 61.44 MSPS for one tick, the timer at 26 ms (a few hours).
if [ "$ONLY1K" = 0 ]; then
  ip 64k 16
  [ "$FFT" = 1 ] && row n64k_gaps_bp        64k      16 PASS "GAPS BACKPRESSURE"
  [ "$TOP" = 1 ] && trow t64k_fast_off1    64k 16 4069.0  1    6500000 1     normal   PASS ""
fi

for d in "$W"/n[0-9]*/check.log; do [ -f "$d" ] || continue; echo "$(basename "$(dirname "$d")"): $(grep -E '^check bins|^info' "$d" | cut -c15- | tr '\n' ';')"; done
[ "$fail" = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit "$fail"
