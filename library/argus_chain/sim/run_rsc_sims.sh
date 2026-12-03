#!/usr/bin/env bash
# ARGUS-116, rung D.1: xsim of rx_shift_clip (library/argus_chain), checked by
# rsc_sim.py against its own model.
#
#   ./run_rsc_sims.sh
#     Vivado 2026.1 (xvlog, xelab, xsim); python3, stdlib only.
#
# Rows, negative controls first (fault variants in rx_shift_clip.v). Each
# prints the expected verdict, the verdict, and for a negative control the
# check that must fail:
#   neg_sign15      the output takes its sign from din[15]:       shift
#   neg_word_clip   the clip compare reads the 16-bit word:       clip
#   neg_thr_pos     +2046 counts as a clip:                       clip
#   neg_thr_neg     -2047 counts as a clip:                       clip
#   neg_wrap        the count wraps instead of saturating:        clip
#   neg_clear_race  a clip on the clear beat counts:              clip
#   nominal         every check passes
#
# Exit 0 only if every row is as expected. Work files stay in the printed
# temp directory.
set -u
cd "$(dirname "$0")"
SIM="$PWD"
LIBD="$(cd .. && pwd)"
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null

W="$(mktemp -d -t argus_rsc.XXXXXX)"
echo "work: $W"
fail=0

row() {     # row NAME EXPECT MUSTFAIL [DEFINE]
  local name="$1" expect="$2" mustfail="$3" def="${4:-}" d="$W/$1" got defs=()
  [ -n "$def" ] && defs=(-d "$def")
  mkdir -p "$d"
  if ! ( cd "$d" && xvlog "${defs[@]}" "$LIBD/rx_shift_clip.v" "$SIM/tb_rx_shift_clip.v" >xvlog.log 2>&1 \
         && xelab tb_rx_shift_clip -s s >xelab.log 2>&1 && xsim s -R >run.log 2>&1 ) \
     || ! grep -q "^TB:" "$d/run.log"; then
    echo "BUILD ERROR $name (see $d)"; fail=1; return
  fi
  python3 -B "$SIM/rsc_sim.py" check "$d" >"$d/check.log" 2>&1
  if grep -q "RESULT: PASS" "$d/check.log"; then got=PASS; else got=FAIL; fi
  printf "%-15s %-6s %-6s %s\n" "$name" "$expect" "$got" "$(grep -m1 "^TB:" "$d/run.log" | cut -c5-)"
  [ "$got" = "$expect" ] || { fail=1; sed 's/^/    /' "$d/check.log"; }
  if [ -n "$mustfail" ]; then
    if grep -q "^check $mustfail *FAIL" "$d/check.log"; then
      grep "^check $mustfail" "$d/check.log" | cut -c1-200 | sed 's/^/    /'
    else
      echo "    $mustfail did not fail"; fail=1
    fi
  fi
}

printf "%-15s %-6s %-6s %s\n" row expect got bench
row neg_sign15     FAIL shift RX_SHIFT_CLIP_FAULT_SIGN15
row neg_word_clip  FAIL clip  RX_SHIFT_CLIP_FAULT_WORD_CLIP
row neg_thr_pos    FAIL clip  RX_SHIFT_CLIP_FAULT_THR_POS
row neg_thr_neg    FAIL clip  RX_SHIFT_CLIP_FAULT_THR_NEG
row neg_wrap       FAIL clip  RX_SHIFT_CLIP_FAULT_WRAP
row neg_clear_race FAIL clip  RX_SHIFT_CLIP_FAULT_CLEAR_RACE
row nominal        PASS ""
sed 's/^/    /' "$W/nominal/check.log"

if [ $fail -eq 0 ]; then echo "ALL ROWS AS EXPECTED"; else echo "SOME ROWS NOT AS EXPECTED"; fi
exit $fail
