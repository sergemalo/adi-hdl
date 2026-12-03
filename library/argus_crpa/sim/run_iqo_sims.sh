#!/usr/bin/env bash
# ARGUS-115, rung D.2: xsim of CRPA's iq_override behind axi_iq_ctrl
# (library/argus_crpa), checked by iqo_sim.py against its own LFSR model.
#
#   ./run_iqo_sims.sh
#     Vivado 2026.1 (xvlog, xelab, xsim); python3, stdlib only.
#
# Rows, negative controls first. Each prints the expected verdict, the
# verdict, and for a negative control the check that must fail:
#   neg_skip   the bench loses one beat of phase 4: lfsr4 fails on every lane
#   neg_pass   lane 5's output is its input with bit 0 flipped: idle1 fails
#   neg_drop   the nominal record, lane 3's sample 1000 removed: lfsr4 fails
#   neg_dup    the nominal record, lane 6's sample 5000 repeated: lfsr4 fails
#   neg_poly   the model on x^16+x^14+x^13+x^12+1: lfsr4 fails
#   neg_seed0  the model takes a zero seed as 0: hold3 fails
#   nominal    every check passes
#
# Exit 0 only if every row is as expected. Work files stay in the printed
# temp directory.
set -u
cd "$(dirname "$0")"
SIM="$PWD"
LIBD="$(cd .. && pwd)"
COMMON="$(cd ../../common && pwd)"
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null

W="$(mktemp -d -t argus_iqo.XXXXXX)"
echo "work: $W"
fail=0

build() {   # build NAME DEFINE...: compile, elaborate and run the bench in $W/NAME
  local d="$W/$1" defs=()
  shift
  for x in "$@"; do defs+=(-d "$x"); done
  mkdir -p "$d"
  ( cd "$d" && xvlog "${defs[@]}" "$COMMON/up_axi.v" "$LIBD/axi_iq_ctrl.v" "$LIBD/iq_override.v" \
        "$SIM/tb_iq_override.v" >xvlog.log 2>&1 \
      && xelab tb_iq_override -s s >xelab.log 2>&1 \
      && xsim s -R >run.log 2>&1 ) || { echo "BUILD ERROR $(basename "$d") (see $d)"; return 1; }
  grep -q "^TB:" "$d/run.log" || { echo "NO END $(basename "$d") (see $d/run.log)"; return 1; }
}

row() {     # row NAME RECORD EXPECT MUSTFAIL [CHECK OPTIONS]
  local name="$1" rec="$2" expect="$3" mustfail="$4" got
  shift 4
  python3 -B "$SIM/iqo_sim.py" check "$W/$rec" "$@" >"$W/$name.check" 2>&1
  if grep -q "RESULT: PASS" "$W/$name.check"; then got=PASS; else got=FAIL; fi
  printf "%-10s %-6s %-6s %s\n" "$name" "$expect" "$got" "$(grep -m1 "^TB:" "$W/$rec/run.log" | cut -c5-)"
  [ "$got" = "$expect" ] || { fail=1; sed 's/^/    /' "$W/$name.check"; }
  if [ -n "$mustfail" ]; then
    if grep -q "^check $mustfail *FAIL" "$W/$name.check"; then
      grep "^check $mustfail" "$W/$name.check" | cut -c1-200 | sed 's/^/    /'
    else
      echo "    $mustfail did not fail"; fail=1
    fi
  fi
}

build nominal || exit 2
build neg_skip NEG_SKIP || exit 2
build neg_pass NEG_PASS || exit 2

printf "%-10s %-6s %-6s %s\n" row expect got bench
row neg_skip  neg_skip FAIL lfsr4
row neg_pass  neg_pass FAIL idle1
row neg_drop  nominal  FAIL lfsr4 --drop 3:1000
row neg_dup   nominal  FAIL lfsr4 --dup 6:5000
row neg_poly  nominal  FAIL lfsr4 --neg-poly
row neg_seed0 nominal  FAIL hold3 --neg-seed0
row nominal   nominal  PASS ""
sed 's/^/    /' "$W/nominal.check"

if [ $fail -eq 0 ]; then echo "ALL ROWS AS EXPECTED"; else echo "SOME ROWS NOT AS EXPECTED"; fi
exit $fail
