#!/usr/bin/env bash
# ARGUS-119, rung D.5: xsim of tx_pattern_check (library/argus_chain) on the
# real TX FIFO path (util_upack2 + util_rfifo at the 2R2T ratio), checked by
# tpc_sim.py against RnP docs/spec/tx-pattern.md.
#
#   ./run_tpc_sims.sh [--rnp PATH]
#     Vivado 2026.1 (xvlog, xelab, xsim); python3, stdlib only. --rnp: the
#     RnP repository, for rnp/txpattern.py (default ../../../../RnP).
#
# Rows, negative controls first (fault variants in tx_pattern_check.v). Each
# prints the expected verdict, the verdict, and for a negative control the
# check that must fail:
#   neg_no_q        Q lanes not compared once locked        misroute_q    fault
#   neg_any_inc     a word ahead of the one expected taken  lost          fault
#   neg_acc_repeat  the frame before the one expected taken repeated      fault
#   neg_no_confirm  lock on frame 0 alone                   junk_frame0   verdict
#   neg_confirm31   lock after frames 1..31                 junk_frame0   verdict
#   neg_no_stop     never done                              clean         verdict
#   neg_no_xchip    locks_differ never set                  chipb_offset  fault
# Then every row of tpc_sim.py with the nominal checker: clean rows must
# pass, fault rows must report their fault (tpc_sim.py rows lists them).
#
# No control removes the enable mask (tx-pattern.md section 2): it cannot
# fail. Over all 14 subsets, util_upack2's routed data on the lanes not
# played is never a pattern word (lanes carry copies of an I lane), and
# util_rfifo's 32-word replay cannot pass the 33-frame lock. The mask stays
# as defence in depth; the subset rows show the nominal checker passes.
#
# Exit 0 only if every row is as expected. Work files stay in the printed
# temp directory.
set -u
cd "$(dirname "$0")"
SIM="$PWD"
LIBD="$(cd .. && pwd)"
LIB="$(cd ../.. && pwd)"
RNP="$(cd ../../../.. && pwd)/RnP"
[ "${1:-}" = "--rnp" ] && RNP="$2"
[ -f "$RNP/rnp/txpattern.py" ] || { echo "rnp/txpattern.py not found under $RNP (use --rnp)"; exit 2; }
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null
GLBL="$XILINX_VIVADO/data/verilog/src/glbl.v"
FILES=("$SIM/tb_tx_pattern_check.v" "$LIBD/tx_pattern_check.v" "$LIB/util_rfifo/util_rfifo.v"
  "$LIB/util_pack/util_upack2/util_upack2.v" "$LIB/util_pack/util_upack2/util_upack2_impl.v"
  "$LIB/util_pack/util_pack_common/pack_shell.v" "$LIB/util_pack/util_pack_common/pack_ctrl.v"
  "$LIB/util_pack/util_pack_common/pack_interconnect.v" "$LIB/util_pack/util_pack_common/pack_network.v"
  "$LIB/common/util_pipeline_stage.v" "$LIB/common/ad_perfect_shuffle.v" "$LIB/common/ad_mem.v"
  "$LIB/xilinx/util_clkdiv/util_clkdiv.v" "$GLBL")

W="$(mktemp -d -t argus_tpc.XXXXXX)"
echo "work: $W"
fail=0

build() {   # build VARIANT [DEFINE]
  local b="$W/build_$1" defs=()
  [ -n "${2:-}" ] && defs=(-d "$2")
  mkdir -p "$b"
  ( cd "$b" && xvlog "${defs[@]}" "${FILES[@]}" >xvlog.log 2>&1 \
      && xelab -L unisims_ver tb_tx_pattern_check glbl -s s >xelab.log 2>&1 ) \
    || { echo "BUILD ERROR $1 (see $b)"; fail=1; return 1; }
}

run() {     # run NAME ROW EXPECT MUSTFAIL VARIANT
  local name="$1" r="$2" expect="$3" mustfail="$4" b="$W/build_$5" d="$W/$1" got boff
  mkdir -p "$d"
  python3 -B "$SIM/tpc_sim.py" gen "$r" "$d" --rnp "$RNP" || { echo "GEN ERROR $name"; fail=1; return; }
  boff="$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['boff'])" "$d/row.json")"
  cp "$d/stim.mem" "$b/stim.mem"
  ( cd "$b" && xsim s -R --testplusarg "boff=$boff" >"$d/run.log" 2>&1 && mv rec.txt "$d/rec.txt" )
  if ! grep -q "^TB: [0-9]" "$d/run.log"; then echo "SIM ERROR $name (see $d)"; fail=1; return; fi
  python3 -B "$SIM/tpc_sim.py" check "$d" --rnp "$RNP" >"$d/check.log" 2>&1
  if grep -q "RESULT: PASS" "$d/check.log"; then got=PASS; else got=FAIL; fi
  printf "%-16s %-14s %-6s %-6s %s\n" "$name" "$r" "$expect" "$got" "$(grep -m1 "^TB:" "$d/run.log" | cut -c5-)"
  [ "$got" = "$expect" ] || { fail=1; sed 's/^/    /' "$d/check.log"; }
  if [ -n "$mustfail" ]; then
    if grep -q "^check $mustfail *FAIL" "$d/check.log"; then
      grep "^check $mustfail" "$d/check.log" | cut -c1-200 | sed 's/^/    /'
    else
      echo "    $mustfail did not fail"; fail=1
    fi
  fi
}

build nominal ""
build no_q        TX_PATTERN_CHECK_FAULT_NO_Q
build any_inc     TX_PATTERN_CHECK_FAULT_ANY_INC
build acc_repeat  TX_PATTERN_CHECK_FAULT_ACCEPT_REPEAT
build no_confirm  TX_PATTERN_CHECK_FAULT_NO_CONFIRM
build confirm31   TX_PATTERN_CHECK_FAULT_CONFIRM31
build no_stop     TX_PATTERN_CHECK_FAULT_NO_STOP
build no_xchip    TX_PATTERN_CHECK_FAULT_NO_XCHIP
[ $fail -eq 0 ] || { echo "SOME BUILDS FAILED"; exit 1; }

printf "%-16s %-14s %-6s %-6s %s\n" run row expect got bench
run neg_no_q       misroute_q   FAIL fault   no_q
run neg_any_inc    lost         FAIL fault   any_inc
run neg_acc_repeat repeated     FAIL fault   acc_repeat
run neg_no_confirm junk_frame0  FAIL verdict no_confirm
run neg_confirm31  junk_frame0  FAIL verdict confirm31
run neg_no_stop    clean        FAIL verdict no_stop
run neg_no_xchip   chipb_offset FAIL fault   no_xchip
for r in $(python3 -B "$SIM/tpc_sim.py" rows | cut -d' ' -f1); do
  run "$r" "$r" PASS "" nominal
done
for r in $(python3 -B "$SIM/tpc_sim.py" rows | cut -d' ' -f1); do
  echo "  $r:"; grep "^check" "$W/$r/check.log" | cut -c1-160 | sed 's/^/    /'
done

if [ $fail -eq 0 ]; then echo "ALL ROWS AS EXPECTED"; else echo "SOME ROWS NOT AS EXPECTED"; fi
exit $fail
