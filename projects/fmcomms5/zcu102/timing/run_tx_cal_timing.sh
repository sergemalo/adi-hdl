#!/usr/bin/env bash
# ARGUS-92: do CRPA's FIR and PHASE close timing on l_clk (4.00 ns) on the
# ZCU102, as the TX instance between util_rfifo and axi_ad9361 would run?
#
#   ./run_tx_cal_timing.sh [CRPA source dir]   (needs Vivado 2026.1, about 2.5 min)
#
# Default source dir: ~/w/adi-hdl/projects/fmcomms5/zc702 (read only).
# Out of context, in an empty device: optimistic against the full design;
# only a full build settles it. Exit 0 only if every expectation holds.
# Reports and the routed checkpoint stay in the printed temp directory.
set -u
cd "$(dirname "$0")"
HERE="$PWD"
SRC="${1:-$HOME/w/adi-hdl/projects/fmcomms5/zc702}"
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
[ -f "$SRC/fir_i0.v" ] || { echo "no fir_i0.v in $SRC"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null

W="$(mktemp -d -t tx_cal_timing.XXXXXX)"
echo "work dir: $W"
( cd "$W" && vivado -mode batch -nojournal -log vivado.log \
    -source "$HERE/tx_cal_timing.tcl" -tclargs "$SRC" >/dev/null 2>&1 ) \
  || { echo "VIVADO ERROR (see $W/vivado.log)"; exit 2; }

val() { grep -m1 "^$1 " "$W/vivado.log" | awk '{print $2}'; }
fail=0
row() {   # name got expect-description test
  local name="$1" got="$2" want="$3" ok="$4"
  printf '%-28s %-10s %-26s %s\n' "$name" "$got" "$want" "$([ "$ok" = 1 ] && echo AS-EXPECTED || echo UNEXPECTED)"
  [ "$ok" = 1 ] || fail=1
}
ge() { awk -v a="$1" -v b="$2" 'BEGIN{print (a+0 >= b+0) ? 1 : 0}'; }
lt() { awk -v a="$1" -v b="$2" 'BEGIN{print (a+0 <  b+0) ? 1 : 0}'; }

wns4=$(val RESULT_WNS_4NS); whs4=$(val RESULT_WHS_4NS); wns2=$(val RESULT_WNS_2NS)
dfir=$(val RESULT_DSP_FIR); dph=$(val RESULT_DSP_PHASE)
unc=$(grep -c "There are [1-9][0-9]* pins that are not constrained for maximum delay\.\|There are [1-9][0-9]* register/latch pins with no clock" "$W/check_timing.rpt")

printf '%-28s %-10s %-26s %s\n' "check" "got" "expected" "verdict"
row "setup slack at 4.00 ns"     "$wns4" ">= 0 ns"                 "$(ge "$wns4" 0)"
row "hold slack"                 "$whs4" ">= 0 ns"                 "$(ge "$whs4" 0)"
row "neg. control: setup at 2 ns" "$wns2" "< 0 ns (must fail)"     "$(lt "$wns2" 0)"
row "unclocked/untimed internal" "$unc"  "0"                       "$([ "$unc" = 0 ] && echo 1 || echo 0)"
row "DSPs in FIR (6 lanes)"      "$dfir" "> 0 (not trimmed)"      "$(lt 0 "${dfir:-0}")"
row "DSPs in PHASE (4 ch)"       "$dph"  "> 0 (not trimmed)"      "$(lt 0 "${dph:-0}")"
echo
[ "$fail" = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit "$fail"
