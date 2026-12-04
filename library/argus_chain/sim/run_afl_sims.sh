#!/usr/bin/env bash
# ARGUS-118, ARGUS-119, rung D.4: xsim of argus_flags (library/argus_chain), with
# rx_shift_clip on its clip ports, checked by afl_sim.py against its own model.
#
#   ./run_afl_sims.sh
#     Vivado 2026.1 (xvlog, xelab, xsim); python3, stdlib only.
#
# Rows, negative controls first (fault variants in argus_flags.v). Each
# prints the expected verdict, the verdict, and for a negative control the
# check that must fail:
#   neg_w0_clear   a write of 0 clears too:                          w1c
#   neg_raw_sync   sat bits sticky at 100 MHz, the raw one-clock
#                  event through a 2-FF synchronizer (misses l_clk):  pulse
#   neg_xfer       the same through up_xfer_status (an event from
#                  before a clear comes back after it):               clear
#   neg_len_live   tx_chk_length takes TX_CHK_LENGTH at the pulse,
#                  not as the arm took it:                            txlen
#   nominal        fs 61.44 MSPS: every check passes
#   nominal_slow   fs 30.72 MSPS: every check passes
#
# Exit 0 only if every row is as expected. Work files stay in the printed
# temp directory.
set -u
cd "$(dirname "$0")"
SIM="$PWD"
LIBD="$(cd .. && pwd)"
LIB="$(cd ../.. && pwd)"
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null

W="$(mktemp -d -t argus_afl.XXXXXX)"
echo "work: $W"
fail=0

row() {     # row NAME EXPECT MUSTFAIL [DEFINE]
  local name="$1" expect="$2" mustfail="$3" def="${4:-}" d="$W/$1" got defs=()
  [ -n "$def" ] && defs=(-d "$def")
  mkdir -p "$d"
  if ! ( cd "$d" && xvlog "${defs[@]}" "$LIB/common/up_axi.v" "$LIB/common/up_xfer_status.v" \
           "$LIB/util_cdc/sync_bits.v" "$LIB/util_cdc/sync_data.v" \
           "$LIBD/rx_shift_clip.v" "$LIBD/argus_flags.v" "$SIM/tb_argus_flags.v" >xvlog.log 2>&1 \
         && xelab tb_argus_flags -s s >xelab.log 2>&1 && xsim s -R >run.log 2>&1 ) \
     || ! grep -q "^TB:" "$d/run.log"; then
    echo "BUILD ERROR $name (see $d)"; fail=1; return
  fi
  python3 -B "$SIM/afl_sim.py" check "$d" >"$d/check.log" 2>&1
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
row neg_w0_clear   FAIL w1c   ARGUS_FLAGS_FAULT_W0_CLEAR
row neg_raw_sync   FAIL pulse ARGUS_FLAGS_FAULT_RAW_SYNC
row neg_xfer       FAIL clear ARGUS_FLAGS_FAULT_XFER
row neg_len_live   FAIL txlen ARGUS_FLAGS_FAULT_LEN_LIVE
row nominal        PASS ""
row nominal_slow   PASS ""    ARGUS_FLAGS_TB_SLOW
for r in nominal nominal_slow; do echo "  $r:"; sed 's/^/    /' "$W/$r/check.log"; done

if [ $fail -eq 0 ]; then echo "ALL ROWS AS EXPECTED"; else echo "SOME ROWS NOT AS EXPECTED"; fi
exit $fail
