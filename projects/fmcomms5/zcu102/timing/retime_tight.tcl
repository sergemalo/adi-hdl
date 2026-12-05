# ARGUS-121, D.10's negative control: the same build re-timed with l_clk
# tighter than it was built for must fail timing, or a "timing met" proves
# nothing.
#
#   vivado -mode batch -nolog -nojournal -source timing/retime_tight.tcl \
#     -tclargs fmcomms5_zcu102.runs/impl_1/system_top_routed.dcp [PERIOD_NS]
#
# Read only. Re-times rx_0_clk (l_clk; divclk is derived from it) at
# PERIOD_NS (default 3.0, against the 4.00 of system_constr.xdc) and prints
# the setup WNS before and after. RESULT: PASS when the build meets 4.00 ns
# and fails at PERIOD_NS, as it must.
set dcp [lindex $argv 0]
set period [expr {[llength $argv] >= 2 ? [lindex $argv 1] : 3.0}]
open_checkpoint $dcp

proc lclk_wns {} {
  set p [get_timing_paths -quiet -setup -max_paths 1 -to [get_clocks rx_0_clk]]
  return [expr {$p eq "" ? "none" : [get_property SLACK $p]}]
}

set before [lclk_wns]
puts "rx_0_clk at [get_property PERIOD [get_clocks rx_0_clk]] ns: setup WNS $before ns"
create_clock -name rx_0_clk -period $period [get_ports rx_clk_in_0_p]
set after [lclk_wns]
puts "rx_0_clk at $period ns: setup WNS $after ns"
report_timing_summary -max_paths 5 -file retime_tight.rpt
set ok [expr {$before ne "none" && $after ne "none" && $before >= 0 && $after < 0}]
puts "RESULT: [expr {$ok ? "PASS" : "FAIL"}] (met at 4.00 ns, failed at $period ns: [expr {$ok ? "yes" : "no"}])"
