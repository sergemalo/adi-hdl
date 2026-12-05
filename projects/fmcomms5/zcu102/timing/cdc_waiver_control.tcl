# ARGUS-121, D.10: the CDC waivers' negative control. A waiver that hides
# more than its crossing, or a cdc check that passes with a waiver missing,
# proves nothing.
#
#   vivado -mode batch -nolog -nojournal -source timing/cdc_waiver_control.tcl \
#     -tclargs fmcomms5_zcu102.runs/impl_1/system_top_routed.dcp
#
# Read only (the deletion below lives in this session). On the build's
# checkpoint:
#   1. scope: every waived critical line is one of the three approved classes,
#      each within one chain or one direction: a chain's IQ controller DC and
#      seed registers into its IQO, its PHASE controller banks into its
#      rotators' DSP A port, argus_flags' clear mask into the sticky bits of
#      the same direction (argus_chain_constr.xdc, argus_flags_constr.xdc);
#      and no unwaived critical line in the new cells;
#   2. control: delete the TX PHASE waivers (found by their pins), re-run
#      report_cdc: critical lines must come back in the new cells, all of
#      them TX PHASE.
# RESULT: PASS when both hold.
open_checkpoint [lindex $argv 0]

proc crit {args} {
  # source and destination of each critical detail line in the new cells
  set r {}
  foreach line [split [report_cdc -severity Critical -details {*}$args -return_string] "\n"] {
    if {![regexp {^\s*\d+\s+CDC-\d+\s+Critical} $line]} { continue }
    if {![regexp {(rx_chain|tx_chain|_iq_ctrl|_fir_ctrl|_phase_ctrl|argus_flags)/} $line]} { continue }
    if {[lindex $line end] in {Y N}} { set line [lrange $line 0 end-1] }   ;# -waived adds a Waived column
    lappend r [lrange $line end-1 end]
  }
  return $r
}

set classes {
  {/(rx|tx)_iq_ctrl/inst/up_(dc|seed)_reg\S* \S*/\1_chain/inst/i_iqo/(dc|seed)_r_reg}
  {/(rx|tx)_phase_ctrl/inst/c[ab]_reg\S* \S*/\1_chain/inst/i_phase/ch\[\d\]\.u_rot/\S*DSP_A_B_DATA_INST/A\[}
  {/argus_flags/inst/i_afl_(rx|tx)_sat_req/mask_reg\S* \S*/argus_flags/inst/\1_sat_reg}
}
proc in_class {pair pats} {
  foreach p $pats { if {[regexp $p [join $pair " "]]} { return 1 } }
  return 0
}

set ok 1

# 1. scope
set waived [crit -waived]
set stray {}
foreach w $waived { if {![in_class $w $classes]} { lappend stray $w } }
set open0 [crit]
puts "control scope:   [llength $waived] waived critical lines, [llength $stray] outside the three classes[expr {[llength $stray] ? ", first: [lindex $stray 0]" : ""}]; [llength $open0] unwaived in the new cells"
if {[llength $waived] == 0 || [llength $stray] || [llength $open0]} { set ok 0 }

# 2. control
set pins [get_pins -hier -filter \
  {NAME =~ */tx_chain/inst/i_phase/*u_rot/*DSP_A_B_DATA_INST/* && BUS_NAME == A && DIRECTION == IN}]
set wv [get_waivers -quiet -type CDC -of_objects $pins]
puts "control delete:  [llength $wv] TX PHASE waivers on [llength $pins] DSP A pins: $wv"
delete_waivers $wv
set open1 [crit]
set other {}
foreach o $open1 {
  if {![regexp {/tx_phase_ctrl/\S* \S*/tx_chain/inst/i_phase/} [join $o " "]]} { lappend other $o }
}
puts "control reopen:  [llength $open1] unwaived critical lines in the new cells, [llength $other] not TX PHASE[expr {[llength $other] ? ", first: [lindex $other 0]" : ""}]"
if {[llength $wv] != 2 || [llength $open1] == 0 || [llength $other]} { set ok 0 }

puts "RESULT: [expr {$ok ? "PASS" : "FAIL"}]"
