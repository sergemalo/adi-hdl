#!/usr/bin/env bash
# ARGUS-93: does the spectrum block close timing at sys_250m_clk (4.00 ns)
# on the ZCU102, and what does it use?
#
#   ./run_argus_spectrum_timing.sh [TOP]   (Vivado 2026.1, a few minutes)
#     TOP argus_spectrum_fft (default): window, FFT 64K BFP, packetizer
#     TOP argus_spectrum: the whole block, l_clk at 4.069 ns (245.76 MHz)
#
# Out of context, in an empty device: optimistic against the full design;
# only a full build settles it. Ports are not registered: input-to-output
# paths (m_ready to the core's tready) are not timed here. Exit 0 only if
# every expectation holds. Reports stay in the printed temp directory.
set -u
TOP="${1:-argus_spectrum_fft}"
case "$TOP" in argus_spectrum_fft|argus_spectrum) ;; *) echo "unknown top $TOP"; exit 3 ;; esac
cd "$(dirname "$0")"
LIBD="$(cd .. && pwd)"
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null
W="$(mktemp -d -t argus_spectrum_timing.XXXXXX)"
echo "work dir: $W"
( cd "$W" && vivado -mode batch -nojournal -log vivado.log \
    -source "$LIBD/timing/argus_spectrum_timing.tcl" -tclargs "$LIBD" 16 "$TOP" >/dev/null 2>&1 ) \
  || { echo "VIVADO ERROR (see $W/vivado.log)"; exit 2; }
val() { grep -m1 "^$1 " "$W/vivado.log" | awk '{print $2}'; }
fail=0
row() {   # name got expect-description test
  printf '%-30s %-10s %-24s %s\n' "$1" "$2" "$3" "$([ "$4" = 1 ] && echo AS-EXPECTED || echo UNEXPECTED)"
  [ "$4" = 1 ] || fail=1
}
ge() { awk -v a="$1" -v b="$2" 'BEGIN{print (a+0 >= b+0) ? 1 : 0}'; }
lt() { awk -v a="$1" -v b="$2" 'BEGIN{print (a+0 <  b+0) ? 1 : 0}'; }
wns4=$(val RESULT_WNS_4NS); whs4=$(val RESULT_WHS_4NS); wns2=$(val RESULT_WNS_2NS)
bram=$(val RESULT_BRAM36); bwin=$(val RESULT_BRAM36_WINDOW); dsp=$(val RESULT_DSP); dwin=$(val RESULT_DSP_WINDOW)
unc=$(grep -c "There are [1-9][0-9]* register/latch pins with no clock" "$W/check_timing.rpt")
printf '%-30s %-10s %-24s %s\n' check got expected verdict
row "setup slack at 4.00 ns"       "$wns4" ">= 0 ns"            "$(ge "$wns4" 0)"
row "hold slack"                   "$whs4" ">= 0 ns"            "$(ge "$whs4" 0)"
row "neg. control: setup at 2 ns"  "$wns2" "< 0 ns (must fail)" "$(lt "$wns2" 0)"
row "registers with no clock"      "$unc"  "0"                  "$([ "$unc" = 0 ] && echo 1 || echo 0)"
row "BRAM36, all"                  "$bram" "> 0 (info)"         "$(lt 0 "${bram:-0}")"
row "BRAM36, window table"         "$bwin" "> 0 (not trimmed)"  "$(lt 0 "${bwin:-0}")"
row "DSP48E2, all"                 "$dsp"  "> 0 (info)"         "$(lt 0 "${dsp:-0}")"
row "DSP48E2, window"              "$dwin" "> 0 (not trimmed)"  "$(lt 0 "${dwin:-0}")"
if [ "$TOP" = argus_spectrum ]; then
  bbuf=$(val RESULT_BRAM36_BUFFER); bfifo=$(val RESULT_BRAM36_FIFOS)
  row "BRAM36, capture buffer"     "$bbuf" "128 (64K x 72)"       "$([ "$bbuf" = 128.0 ] && echo 1 || echo 0)"
  row "BRAM36, CH0 and stamp FIFOs" "$bfifo" "> 0 (info)"          "$(lt 0 "${bfifo:-0}")"
  crit=$(val RESULT_CDC_CRITICAL)
  row "CDC, critical (report_cdc)"  "$crit" "0"                  "$([ "$crit" = 0 ] && echo 1 || echo 0)"
fi
echo "LUT cells: $(val RESULT_LUT_CELLS) (a LUT6_2 counts twice; util.rpt has CLB LUTs)"
echo
[ "$fail" = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit "$fail"
