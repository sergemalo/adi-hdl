#!/usr/bin/env bash
# ARGUS-122: xsim of the controllers' per-instance ID (tb_ctrl_ids.v), with
# the IDs read from projects/fmcomms5/zcu102/system_bd.tcl's table, so the
# bench checks the values the bitstream is built with.
#
#   ./run_id_sims.sh
#     Vivado 2026.1 (xvlog, xelab, xsim).
#
# Rows, negative controls first:
#   neg_swap     RX and TX IQO IDs swapped: rx_iq_ctrl and tx_iq_ctrl BAD
#   neg_default  tx_fir_ctrl's ID left out (the block design forgot it): it
#                reads CRPA's "FIR8", BAD
#   nominal      the table as is: all nine OK (six set, three defaults)
#
# Exit 0 only if every row is as expected. Work files stay in the printed
# temp directory.
set -u
cd "$(dirname "$0")"
SIM="$PWD"
LIBD="$(cd .. && pwd)"
COMMON="$(cd ../../common && pwd)"
BD="$(cd ../../.. && pwd)/projects/fmcomms5/zcu102/system_bd.tcl"
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null

# cell -> 0x........ from the table "foreach {cell id} { ... } { set_property CONFIG.ID_VALUE ..."
declare -A ID
table="$(awk '/^foreach \{cell id\} \{/{f=1; next} f && /^\} \{/{exit} f' "$BD")"
while read -r c v; do
  [ -n "$c" ] && ID[$c]="$v"
done < <(echo "$table" | grep -oE '(rx|tx)_(iq|fir|phase)_ctrl +0x[0-9A-Fa-f]{8}')
for c in rx_iq_ctrl tx_iq_ctrl rx_fir_ctrl tx_fir_ctrl rx_phase_ctrl tx_phase_ctrl; do
  [ -n "${ID[$c]:-}" ] || { echo "no ID for $c in $BD"; exit 2; }
done
[ "${#ID[@]}" -eq 6 ] || { echo "the ID table in $BD has ${#ID[@]} entries, not 6"; exit 2; }
echo "system_bd.tcl IDs:"
for c in rx_iq_ctrl tx_iq_ctrl rx_fir_ctrl tx_fir_ctrl rx_phase_ctrl tx_phase_ctrl; do
  echo "  $c ${ID[$c]}"
done

def() {     # def DEFINE CELL: -d DEFINE=32'h........ from the table
  echo "$1=32'h${ID[$2]#0x}"
}

W="$(mktemp -d -t argus_ids.XXXXXX)"
echo "work: $W"
fail=0

build() {   # build NAME DEFINE...: compile, elaborate and run the bench in $W/NAME
  local d="$W/$1" defs=()
  shift
  for x in "$@"; do defs+=(-d "$x"); done
  mkdir -p "$d"
  ( cd "$d" && xvlog "${defs[@]}" "$COMMON/up_axi.v" "$LIBD/axi_iq_ctrl.v" "$LIBD/axi_fir_ctrl.v" \
        "$LIBD/axi_phase_ctrl.v" "$SIM/tb_ctrl_ids.v" >xvlog.log 2>&1 \
      && xelab tb_ctrl_ids -s s >xelab.log 2>&1 \
      && xsim s -R >run.log 2>&1 ) || { echo "BUILD ERROR $(basename "$d") (see $d)"; return 1; }
  grep -q "^TB:" "$d/run.log" || { echo "NO END $(basename "$d") (see $d/run.log)"; return 1; }
}

row() {     # row NAME EXPECT BAD_CELLS: the verdict, and exactly these cells BAD
  local name="$1" expect="$2" want="$3" got bad
  got=$(grep -m1 "^TB:" "$W/$name/run.log" | awk '{print $2}')
  bad=$(grep "^ID .* BAD$" "$W/$name/run.log" | awk '{print $2}' | sort | xargs)
  printf "%-12s %-6s %-6s %s\n" "$name" "$expect" "$got" "$(grep -m1 "^TB:" "$W/$name/run.log" | cut -c5-)"
  grep "^ID" "$W/$name/run.log" | sed 's/^/    /'
  [ "$got" = "$expect" ] || fail=1
  if [ "$bad" != "$want" ]; then echo "    BAD cells: '$bad', expected '$want'"; fail=1; fi
}

NOM=("$(def RX_IQ_ID rx_iq_ctrl)" "$(def TX_IQ_ID tx_iq_ctrl)"
     "$(def RX_FIR_ID rx_fir_ctrl)" "$(def TX_FIR_ID tx_fir_ctrl)"
     "$(def RX_PHASE_ID rx_phase_ctrl)" "$(def TX_PHASE_ID tx_phase_ctrl)")
build neg_swap "$(def RX_IQ_ID tx_iq_ctrl)" "$(def TX_IQ_ID rx_iq_ctrl)" "${NOM[@]:2}" || exit 2
build neg_default "${NOM[@]:0:3}" "${NOM[@]:4}" || exit 2
build nominal "${NOM[@]}" || exit 2

printf "%-12s %-6s %-6s %s\n" row expect got bench
row neg_swap    FAIL "rx_iq_ctrl tx_iq_ctrl"
row neg_default FAIL "tx_fir_ctrl"
row nominal     PASS ""

if [ $fail -eq 0 ]; then echo "ALL ROWS AS EXPECTED"; else echo "SOME ROWS NOT AS EXPECTED"; fi
exit $fail
