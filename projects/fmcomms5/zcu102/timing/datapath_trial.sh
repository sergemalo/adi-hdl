#!/usr/bin/env bash
# ARGUS-121: placement trial of the datapath before the full build (the
# ARGUS-108 lesson: the placer's DRC stopped a build late). Builds the
# project in ../zcu102_trial (a sibling: fmcomms5_bd.tcl is sourced by a
# relative path), so zcu102/'s project and checkpoints stay untouched; then
# synthesis, opt_design, DRC, place_design, and check_datapath_build.tcl on
# the placed design. No route, no bitstream.
#
#   timing/datapath_trial.sh [JOBS]      (from projects/fmcomms5/zcu102)
#     Vivado 2026.1; the library IPs built as for a normal build. About an
#     hour. Reports and placed.dcp in ../zcu102_trial/trial/.
set -eu
cd "$(dirname "$0")/.."
SRC="$PWD"
T="$(cd .. && pwd)/zcu102_trial"
JOBS="${1:-8}"
VIVADO_SETTINGS="$HOME/tools/Xilinx/2026.1/Vivado/settings64.sh"
[ -f "$VIVADO_SETTINGS" ] || { echo "Vivado 2026.1 not found at $VIVADO_SETTINGS"; exit 2; }
# shellcheck disable=SC1090
source "$VIVADO_SETTINGS" >/dev/null

rm -rf "$T"
mkdir -p "$T/trial"
cp system_top.v system_constr.xdc system_constr_impl.xdc system_bd.tcl "$T/"
# the project as system_project.tcl makes it, without its run
sed -e '/^adi_project_run/d' -e '/axi_ad9361_delay.tcl/d' system_project.tcl >"$T/system_project.tcl"
cd "$T"
vivado -mode batch -nolog -nojournal -source "$SRC/timing/datapath_trial.tcl" -tclargs "$JOBS" \
  >trial/vivado.log 2>&1 || { echo "vivado failed: $T/trial/vivado.log"; tail -30 trial/vivado.log; exit 2; }
grep -E '^(check |info |RESULT:|TRIAL)' trial/vivado.log
grep -q '^RESULT: PASS' trial/vivado.log
