#!/usr/bin/env bash
# ARGUS-117, rung D.3: xsim of CRPA's FIR and PHASE with RnP's changes
# (library/argus_crpa: saturation ports, FIR reset to identity), beside CRPA's
# unmodified source, checked by fp_sim.py against its own model.
#
#   ./run_fp_sims.sh
#     Vivado 2026.1 (xvlog, xelab, xsim); python3, stdlib only; git.
#
# CRPA's unmodified files come from this repository's byte-identical copy
# (commit 18cf53d69), their modules renamed crpa_* in the work directory.
# Fault variants are made in the work directory too; the library is never
# changed.
#
# Rows, negative controls first; each prints the expected verdict, the
# verdict, and for a negative control the check that must fail:
#   neg_tap_m1     phase 4, lane 3's centre tap 65535 (1 LSB low):    idle4
#   neg_tap_p2     phase 4, lane 3's centre tap 65538 (2 LSB high):   idle4
#   neg_no_sat     the saturation stage removed from fir_i0 and
#                  phase_rot (a gain above 1 wraps):                  model3, crpa
#   neg_no_flag    phase_rot's i_sat tied to 0:                       gain
#   neg_reset_zero CRPA's axi_fir_ctrl (resets every tap to 0):       idle1
#   nominal        every check passes
# A 1-LSB-high centre tap (65537) is not a row: in Q2.16 no 16-bit input can
# show it (a 2^-16 gain error rounds away).
#
# Exit 0 only if every row is as expected. Work files stay in the printed
# temp directory.
set -u
cd "$(dirname "$0")"
SIM="$PWD"
LIBD="$(cd .. && pwd)"
COMMON="$(cd ../../common && pwd)"
ORIG=18cf53d69
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null

W="$(mktemp -d -t argus_fp.XXXXXX)"
echo "work: $W"
fail=0

# CRPA's unmodified datapath, renamed
mkdir -p "$W/crpa"
for m in fir_i0 chan_delay fir_bank phase_rot phase_bank; do
  git -C "$LIBD" show "$ORIG:library/argus_crpa/$m.v" \
    | sed -E 's/\b(fir_i0|chan_delay|fir_bank|phase_rot|phase_bank)\b/crpa_\1/g' >"$W/crpa/$m.v" \
    || { echo "cannot read $m.v at $ORIG"; exit 2; }
done
git -C "$LIBD" show "$ORIG:library/argus_crpa/axi_fir_ctrl.v" >"$W/crpa_axi_fir_ctrl.v" || exit 2

# patch FILE OLD NEW: replace exactly one occurrence, or stop
patch1() {
  python3 - "$1" "$2" "$3" <<'PY' || { echo "fault patch failed on $1"; exit 2; }
import sys
p, a, b = sys.argv[1:]
s = open(p).read()
assert s.count(a) == 1, f"{a!r} found {s.count(a)} times"
open(p, "w").write(s.replace(a, b))
PY
}

row() {     # row NAME EXPECT MUSTFAIL[,MUSTFAIL] FAULT [DEFINE]
  local name="$1" expect="$2" mustfail="$3" fault="$4" def="${5:-}" d="$W/$1" got defs=()
  [ -n "$def" ] && defs=(-d "$def")
  mkdir -p "$d/src"
  cp "$LIBD"/{chan_delay,fir_i0,fir_bank,phase_rot,phase_bank,axi_fir_ctrl,axi_phase_ctrl}.v "$d/src/"
  case "$fault" in
    no_sat)
      patch1 "$d/src/fir_i0.v" \
        "dout_fir_r <= hi ? MAXV[DATA_WIDTH-1:0] : lo ? MINV[DATA_WIDTH-1:0] : acc_scl_r[DATA_WIDTH-1:0];" \
        "dout_fir_r <= acc_scl_r[DATA_WIDTH-1:0];"
      patch1 "$d/src/phase_rot.v" "i_out <= sat(shr_i);" "i_out <= shr_i[DATA_WIDTH-1:0];"
      patch1 "$d/src/phase_rot.v" "q_out <= sat(shr_q);" "q_out <= shr_q[DATA_WIDTH-1:0];" ;;
    no_flag)
      patch1 "$d/src/phase_rot.v" "i_sat <= (shr_i > SAT_MAX) || (shr_i < SAT_MIN);" "i_sat <= 1'b0;" ;;
    reset_zero)
      cp "$W/crpa_axi_fir_ctrl.v" "$d/src/axi_fir_ctrl.v" ;;
  esac
  if ! ( cd "$d" && xvlog "${defs[@]}" "$COMMON/up_axi.v" src/chan_delay.v src/fir_i0.v src/fir_bank.v \
           src/phase_rot.v src/phase_bank.v src/axi_fir_ctrl.v src/axi_phase_ctrl.v \
           "$W"/crpa/{chan_delay,fir_i0,fir_bank,phase_rot,phase_bank}.v "$SIM/tb_fir_phase.v" >xvlog.log 2>&1 \
         && xelab tb_fir_phase -s s >xelab.log 2>&1 && xsim s -R >run.log 2>&1 ) \
     || ! grep -q "^TB:" "$d/run.log"; then
    echo "BUILD ERROR $name (see $d)"; fail=1; return
  fi
  python3 -B "$SIM/fp_sim.py" check "$d" >"$d/check.log" 2>&1
  if grep -q "RESULT: PASS" "$d/check.log"; then got=PASS; else got=FAIL; fi
  printf "%-15s %-6s %-6s %s\n" "$name" "$expect" "$got" "$(grep -m1 "^TB:" "$d/run.log" | cut -c5-)${fault:+, $fault}"
  [ "$got" = "$expect" ] || { fail=1; sed 's/^/    /' "$d/check.log"; }
  for m in ${mustfail//,/ }; do
    if grep -q "^check $m *FAIL" "$d/check.log"; then
      grep "^check $m" "$d/check.log" | cut -c1-200 | sed 's/^/    /'
    else
      echo "    $m did not fail"; fail=1
    fi
  done
}

printf "%-15s %-6s %-6s %s\n" row expect got bench
row neg_tap_m1     FAIL idle4  ""         NEG_TAP=65535
row neg_tap_p2     FAIL idle4  ""         NEG_TAP=65538
row neg_no_sat     FAIL model3,crpa no_sat
row neg_no_flag    FAIL gain   no_flag
row neg_reset_zero FAIL idle1  reset_zero
row nominal        PASS ""     ""
sed 's/^/    /' "$W/nominal/check.log"

if [ $fail -eq 0 ]; then echo "ALL ROWS AS EXPECTED"; else echo "SOME ROWS NOT AS EXPECTED"; fi
exit $fail
