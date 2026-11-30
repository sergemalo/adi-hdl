# ARGUS-108: check a routed ZCU102 build for the RX input delays.
#
#   vivado -mode batch -nolog -nojournal -source timing/check_ifdelay_build.tcl \
#     -tclargs fmcomms5_zcu102.runs/impl_1/system_top_routed.dcp
#
# Read only. Prints RESULT: PASS when the design has no IDELAYCTRL and 7
# IDELAYE3 per axi_ad9361 core, all DELAY_FORMAT COUNT, DELAY_TYPE VAR_LOAD,
# with no IODELAY_GROUP (system_constr_impl.xdc).
# Negative control: today's bitstream (216834242, IODELAY_CTRL 1) has 2
# IDELAYCTRLs and must print RESULT: FAIL.
set dcp [lindex $argv 0]
open_checkpoint $dcp
set errors 0
set ctrls [get_cells -quiet -hier -filter {REF_NAME == IDELAYCTRL}]
puts "IDELAYCTRL: [llength $ctrls] (expected 0)"
foreach c $ctrls { puts "  $c at [get_property LOC $c]" }
if {[llength $ctrls] != 0} { incr errors }
foreach core {axi_ad9361_0 axi_ad9361_1} {
  set ds [get_cells -quiet -hier -filter "REF_NAME == IDELAYE3 && NAME =~ *$core/*"]
  set bad 0
  foreach d $ds {
    if {[get_property DELAY_FORMAT $d] ne "COUNT" || [get_property DELAY_TYPE $d] ne "VAR_LOAD"
        || [get_property IODELAY_GROUP $d] ne ""} { incr bad }
  }
  puts "$core: [llength $ds] IDELAYE3 (expected 7), $bad not COUNT/VAR_LOAD with no IODELAY_GROUP"
  if {[llength $ds] != 7 || $bad != 0} { incr errors }
}
puts "RESULT: [expr {$errors == 0 ? "PASS" : "FAIL"}] ($errors errors)"
