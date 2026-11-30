#!/usr/bin/env bash
# ARGUS-108: the RX input delays' startup load (tb_ifdelay_init.v), with the
# real ad_data_in, IDELAYE3 unisim and up_delay_cntrl.
#
#   ./run_ifdelay_sims.sh          (from anywhere; needs Vivado 2026.1)
#
# Rows: a build, the expected verdict, the verdict. Exit 0 only if every
# expectation holds. Logs stay in the printed temp directory.
#
#   neg_not_ready  delay_locked forced to 0: chip B on the board. Must FAIL
#                  (every read 0xFFFFFFFF, no lane loaded).
#   ctrl1          IODELAY_CTRL 1 (ADI's default, today's bitstream). PASS in
#                  simulation: the IDELAYCTRL model reports ready. The board's
#                  chip B failure comes from implementation (placement), which
#                  simulation does not model.
#   ctrl0          IODELAY_CTRL 0 (ARGUS-108): delay_locked tied to 1. PASS.
set -u
cd "$(dirname "$0")"
SIM="$PWD"
LIB="$(cd ../../../../library && pwd)"
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null
GLBL="$XILINX_VIVADO/data/verilog/src/glbl.v"

DEPS="$LIB/xilinx/common/ad_data_in.v $LIB/common/up_delay_cntrl.v $LIB/common/ad_rst.v"

W="$(mktemp -d -t ifdelay.XXXXXX)"
fail=0

row() {     # name expect defines...
  local name="$1" expect="$2" d got note
  shift 2
  d="$W/$name"; mkdir -p "$d"
  # shellcheck disable=SC2086
  if ! ( cd "$d" && xvlog "$@" "$SIM/tb_ifdelay_init.v" $DEPS "$GLBL" >xvlog.log 2>&1 \
         && xelab -L unisims_ver tb_ifdelay_init glbl -s s >xelab.log 2>&1 \
         && xsim s -R >run.log 2>&1 ); then
    echo "BUILD ERROR $name (see $d)"; fail=1; return
  fi
  if grep -q "RESULT: PASS" "$d/run.log"; then got=PASS; else got=FAIL; fi
  note="$(grep -m1 "^lane 6:" "$d/run.log" | cut -c1-60)"
  printf "%-15s %-6s %-6s %s\n" "$name" "$expect" "$got" "$note"
  [ "$got" = "$expect" ] || fail=1
}

printf "%-15s %-6s %-6s %s\n" ROW EXPECT GOT "frame lane"
row neg_not_ready FAIL -d CTRL=0 -d FORCE_NOT_READY
row ctrl1         PASS -d CTRL=1
row ctrl0         PASS -d CTRL=0
echo "logs: $W"
[ $fail -eq 0 ] && echo "ALL AS EXPECTED" || echo "NOT AS EXPECTED"
exit $fail
