#!/usr/bin/env bash
# ARGUS-120, rungs D.6, D.7, D.8: xsim of tx_chain (library/argus_chain) on
# the real TX path: util_upack2 + util_rfifo, the chain, two axi_ad9361_tx
# cores (DATA_SEL mux, valids, sync) and the real IQO, FIR and PHASE AXI
# controllers; checked by tcx_sim.py against its own model of the chain.
#
#   ./run_txc_sims.sh
#     Vivado 2026.1 (xvlog, xelab, xsim); python3, stdlib only; git.
#
# Rows, negative controls first. Each prints the expected verdict, the
# verdict, and for a negative control the check that must fail:
#   neg_swap23        lanes 2 and 3 swapped in tx_chain       idle         chain
#   neg_lane_delay    lane 5 one strobe late in tx_chain      idle         chain
#   neg_no_phs_sat    PHASE's saturation bits tied to 0       phs_gain     sat
#   neg_mux_before    the mute moved before the chain (bench) mute_iqo     mute
#   neg_tap_m1        lane 3's centre tap 65535, declared     ident_tapm1  chain
#                     identity (a 1-LSB error shows on -32768)
#   neg_crpa_fir_ctrl CRPA's axi_fir_ctrl (taps reset to 0)   idle         chain
#                     (D.8's control: a reset value off identity)
# Then every row of tcx_sim.py with the nominal chain, which must pass.
#
# No control puts every FIR lane on dout_valid_out_0 (Arch section 3 wires
# lane n to dout_valid_out_n): it cannot fail. With chip B 1, 2 or 3 l_clk
# off chip A (rows chipb_late, chipb_2, chipb_3), FIR B on chip A's valid
# takes each sample up to 3 l_clk later, and the DAC still takes every
# sample on the same dac_valid, bit-exact (tried 2026-12-04).
#
# CRPA's axi_fir_ctrl comes from this repository's byte-identical copy
# (commit 18cf53d69), as in argus_crpa/sim/run_fp_sims.sh. Exit 0 only if
# every row is as expected. Work files stay in the printed temp directory.
set -u
cd "$(dirname "$0")"
SIM="$PWD"
LIBD="$(cd .. && pwd)"
LIB="$(cd ../.. && pwd)"
CRPA="$LIB/argus_crpa"
ORIG=18cf53d69
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null
GLBL="$XILINX_VIVADO/data/verilog/src/glbl.v"

W="$(mktemp -d -t argus_txc.XXXXXX)"
echo "work: $W"
fail=0

git -C "$LIB" show "$ORIG:library/argus_crpa/axi_fir_ctrl.v" >"$W/crpa_axi_fir_ctrl.v" \
  || { echo "cannot read axi_fir_ctrl.v at $ORIG"; exit 2; }

files() {   # files FIR_CTRL
  echo "$SIM/tb_tx_chain.v" "$LIBD/tx_chain.v" "$LIBD/tx_pattern_check.v" \
    "$CRPA/iq_override.v" "$CRPA/fir_bank.v" "$CRPA/fir_i0.v" "$CRPA/chan_delay.v" \
    "$CRPA/phase_bank.v" "$CRPA/phase_rot.v" "$CRPA/axi_iq_ctrl.v" "$1" "$CRPA/axi_phase_ctrl.v" \
    "$LIB/common/up_axi.v" "$LIB/util_rfifo/util_rfifo.v" \
    "$LIB/util_pack/util_upack2/util_upack2.v" "$LIB/util_pack/util_upack2/util_upack2_impl.v" \
    "$LIB/util_pack/util_pack_common/pack_shell.v" "$LIB/util_pack/util_pack_common/pack_ctrl.v" \
    "$LIB/util_pack/util_pack_common/pack_interconnect.v" "$LIB/util_pack/util_pack_common/pack_network.v" \
    "$LIB/common/util_pipeline_stage.v" "$LIB/common/ad_perfect_shuffle.v" "$LIB/common/ad_mem.v" \
    "$LIB/xilinx/util_clkdiv/util_clkdiv.v" \
    "$LIB/axi_ad9361/axi_ad9361_tx.v" "$LIB/axi_ad9361/axi_ad9361_tx_channel.v" \
    "$LIB/common/up_dac_common.v" "$LIB/common/up_dac_channel.v" "$LIB/common/up_delay_cntrl.v" \
    "$LIB/common/up_xfer_cntrl.v" "$LIB/common/up_xfer_status.v" "$LIB/common/up_clock_mon.v" \
    "$LIB/common/ad_rst.v" "$LIB/common/ad_dds.v" "$LIB/common/ad_dds_1.v" "$LIB/common/ad_dds_2.v" \
    "$LIB/common/ad_dds_sine.v" "$LIB/common/ad_dds_sine_cordic.v" "$LIB/common/ad_dds_cordic_pipe.v" \
    "$LIB/common/ad_iqcor.v" "$LIB/xilinx/common/ad_mul.v" "$GLBL"
}

build() {   # build VARIANT DEFINE|- [FIR_CTRL]
  local b="$W/build_$1" defs=() fc="${3:-$CRPA/axi_fir_ctrl.v}"
  [ "$2" != "-" ] && defs=(-d "$2")
  mkdir -p "$b"
  # shellcheck disable=SC2046
  ( cd "$b" && xvlog "${defs[@]}" $(files "$fc") >xvlog.log 2>&1 \
      && xelab -L unisims_ver -L unimacro_ver tb_tx_chain glbl -s s >xelab.log 2>&1 ) \
    || { echo "BUILD ERROR $1 (see $b)"; fail=1; return 1; }
}

run() {     # run NAME ROW EXPECT MUSTFAIL VARIANT
  local name="$1" r="$2" expect="$3" mustfail="$4" b="$W/build_$5" d="$W/$1" got id plus args
  read -r id plus < <(python3 -B "$SIM/tcx_sim.py" rows | awk -v r="$r" '$1 == r {print $2, $3}')
  [ -n "$id" ] || { echo "NO ROW $r"; fail=1; return; }
  args=(--testplusarg "row=$id")
  [ "$plus" != "-" ] && args+=(--testplusarg "$plus")
  mkdir -p "$d"
  ( cd "$b" && xsim s -R "${args[@]}" >"$d/run.log" 2>&1 && mv rec.txt "$d/rec.txt" )
  if ! grep -q "^TB: row" "$d/run.log"; then echo "SIM ERROR $name (see $d)"; fail=1; return; fi
  python3 -B "$SIM/tcx_sim.py" check "$d" >"$d/check.log" 2>&1
  if grep -q "RESULT: PASS" "$d/check.log"; then got=PASS; else got=FAIL; fi
  printf "%-18s %-12s %-6s %-6s\n" "$name" "$r" "$expect" "$got"
  [ "$got" = "$expect" ] || { fail=1; sed 's/^/    /' "$d/check.log"; }
  if [ -n "$mustfail" ]; then
    if grep -q "^check $mustfail *FAIL" "$d/check.log"; then
      grep "^check $mustfail" "$d/check.log" | cut -c1-200 | sed 's/^/    /'
    else
      echo "    $mustfail did not fail"; fail=1
    fi
  fi
}

build nominal       -
build swap23        TX_CHAIN_FAULT_SWAP23
build lane_delay    TX_CHAIN_FAULT_LANE_DELAY
build no_phs_sat    TX_CHAIN_FAULT_NO_PHS_SAT
build mux_before    TB_FAULT_MUX_BEFORE
build crpa_fir_ctrl -  "$W/crpa_axi_fir_ctrl.v"
[ $fail -eq 0 ] || { echo "SOME BUILDS FAILED"; exit 1; }

printf "%-18s %-12s %-6s %-6s\n" run row expect got
run neg_swap23        idle        FAIL chain swap23
run neg_lane_delay    idle        FAIL chain lane_delay
run neg_no_phs_sat    phs_gain    FAIL sat   no_phs_sat
run neg_mux_before    mute_iqo    FAIL mute  mux_before
run neg_tap_m1        ident_tapm1 FAIL chain nominal
run neg_crpa_fir_ctrl idle        FAIL chain crpa_fir_ctrl
rows=$(python3 -B "$SIM/tcx_sim.py" rows | awk '$1 != "ident_tapm1" {print $1}')
for r in $rows; do
  run "$r" "$r" PASS "" nominal
done
for r in $rows; do
  echo "  $r:"; grep "^check" "$W/$r/check.log" | cut -c1-180 | sed 's/^/    /'
done

if [ $fail -eq 0 ]; then echo "ALL ROWS AS EXPECTED"; else echo "SOME ROWS NOT AS EXPECTED"; fi
exit $fail
