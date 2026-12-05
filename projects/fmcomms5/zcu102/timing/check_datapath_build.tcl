# ARGUS-121: check a ZCU102 build for the datapath and its constraints
# (RnP FPGA architecture, sections 2-4, 6, 9).
#
#   vivado -mode batch -nolog -nojournal -source timing/check_datapath_build.tcl \
#     -tclargs fmcomms5_zcu102.runs/impl_1/system_top_routed.dcp [OUT_DIR]
#
# Also sourced by timing/datapath_trial.tcl on the placed design it holds open
# (argv empty: the current design). Read only; reports go to OUT_DIR
# (default: the current directory). Prints "check NAME PASS|FAIL detail"
# per check, then RESULT: PASS or FAIL.
#
#   cells   the nine block-design cells exist, each with logic in it
#   sync    the chains' synchronizer first stages: 10 cells (IQO's enable,
#           mode and hold, FIR's and PHASE's select, both chains), ASYNC_REG,
#           every path into them a false path
#   bus     the controllers' value buses: paths from each chain's controllers
#           into the chain exist, and the worst one is a datapath-only max
#           delay of 4 ns (TX, l_clk) or 8 ns (RX, divclk)
#   flags   argus_flags_constr.xdc matched its synchronizers
#   groups  no set_clock_groups names the AXI clock with l_clk or divclk
#   cdc     report_cdc: no unwaived critical crossing in the new cells (the
#           waivers are scoped in the two xdc files; cdc.rpt has them all)
#   timing  setup and hold met (reported for a placed design, where the
#           router has not run: an estimate)
#   util    LUTs, registers, BRAM, DSPs of the whole design and of the new
#           cells, against Arch section 9 (reported, not judged)

set out "."
if {[llength $argv] >= 1} {
  open_checkpoint [lindex $argv 0]
  if {[llength $argv] >= 2} { set out [lindex $argv 1] }
}
file mkdir $out
set results {}

proc report_check {name ok detail} {
  upvar results results
  lappend results $ok
  puts [format "check %-7s %s %s" $name [expr {$ok ? "PASS" : "FAIL"}] $detail]
}

proc cells_of {pat} {
  return [get_cells -quiet -hier -filter "NAME =~ $pat && IS_PRIMITIVE"]
}

# ---------------------------------------------------------------- cells
set new {rx_chain tx_chain rx_iq_ctrl rx_fir_ctrl rx_phase_ctrl
         tx_iq_ctrl tx_fir_ctrl tx_phase_ctrl argus_flags}
set miss {}
set sizes {}
foreach c $new {
  set n [llength [cells_of "*/$c/*"]]
  lappend sizes "$c $n"
  if {$n == 0} { lappend miss $c }
}
report_check cells [expr {[llength $miss] == 0}] \
  [expr {[llength $miss] ? "missing or empty: $miss" : "primitives: [join $sizes {, }]"}]

# ---------------------------------------------------------------- sync
set meta [get_cells -quiet -hier -filter { \
  (NAME =~ *rx_chain/*i_iqo/*_meta_reg*   || NAME =~ *tx_chain/*i_iqo/*_meta_reg*   || \
   NAME =~ *rx_chain/*i_fir/sel_meta_reg*   || NAME =~ *tx_chain/*i_fir/sel_meta_reg*   || \
   NAME =~ *rx_chain/*i_phase/sel_meta_reg* || NAME =~ *tx_chain/*i_phase/sel_meta_reg*) && IS_SEQUENTIAL}]
set noasync 0
set timed 0
foreach c $meta {
  if {![get_property ASYNC_REG $c]} { incr noasync }
  set p [get_timing_paths -quiet -to [get_pins -quiet $c/D] -max_paths 1]
  if {$p ne "" && [get_property EXCEPTION $p] ne "False Path"} { incr timed }
}
report_check sync [expr {[llength $meta] == 10 && $noasync == 0 && $timed == 0}] \
  "[llength $meta] first stages (expected 10), $noasync without ASYNC_REG, $timed with a timed path in"

# ---------------------------------------------------------------- bus
set bad {}
set det {}
foreach {chain req} {tx 4.000 rx 8.000} {
  set from [get_cells -quiet -hier -filter \
    "(NAME =~ *${chain}_iq_ctrl/* || NAME =~ *${chain}_fir_ctrl/* || NAME =~ *${chain}_phase_ctrl/*) && IS_SEQUENTIAL"]
  set to [get_cells -quiet -hier -filter \
    "NAME =~ *${chain}_chain/* && IS_PRIMITIVE && (IS_SEQUENTIAL || PRIMITIVE_GROUP == ARITHMETIC)"]
  set p [get_timing_paths -quiet -from $from -to $to -max_paths 1 -nworst 1]
  if {$p eq ""} {
    lappend bad "$chain: no path from its controllers into the chain"
    continue
  }
  set exc [get_property EXCEPTION $p]
  set r   [get_property REQUIREMENT $p]
  lappend det "$chain worst slack [get_property SLACK $p] ns, requirement $r, $exc"
  if {![string match -nocase "*max*delay*datapath*only*" $exc] || abs($r - $req) > 0.001} {
    lappend bad "$chain: worst path is \"$exc\" at $r ns, expected max delay datapath only $req"
  }
}
report_check bus [expr {[llength $bad] == 0}] [join [concat $bad $det] "; "]

# ---------------------------------------------------------------- flags
set fs1 [get_cells -quiet -hier -filter {NAME =~ *i_afl_*cdc_sync_stage1_reg* && IS_SEQUENTIAL}]
set noasync 0
foreach c $fs1 { if {![get_property ASYNC_REG $c]} { incr noasync } }
report_check flags [expr {[llength $fs1] > 0 && $noasync == 0}] \
  "[llength $fs1] argus_flags synchronizer first stages, $noasync without ASYNC_REG"

# ---------------------------------------------------------------- groups
set xdc [file join $out constraints.xdc]
write_xdc -force -exclude_physical $xdc
set fh [open $xdc]
set groups {}
foreach line [split [read $fh] "\n"] {
  if {[string match "set_clock_groups*" $line] &&
      [regexp {clk_pl_0} $line] && [regexp {rx_0_clk|clk_div_sel} $line]} {
    lappend groups $line
  }
}
close $fh
report_check groups [expr {[llength $groups] == 0}] \
  [expr {[llength $groups] ? [join $groups " | "] : "no whole-group declaration between the AXI clock and l_clk or divclk"}]

# ---------------------------------------------------------------- cdc
report_cdc -details -show_waiver -file [file join $out cdc.rpt]
proc crit_lines {args} {
  # critical detail lines: those in the new cells, and the others (ADI's)
  set new {}
  set other 0
  foreach line [split [report_cdc -severity Critical -details {*}$args -return_string] "\n"] {
    if {![regexp {^\s*\d+\s+CDC-\d+\s+Critical} $line]} { continue }
    if {[regexp {(rx_chain|tx_chain|_iq_ctrl|_fir_ctrl|_phase_ctrl|argus_flags)/} $line]} {
      lappend new [string trim $line]
    } else {
      incr other
    }
  }
  return [list $new $other]
}
lassign [crit_lines] hits other
lassign [crit_lines -waived] waived _
report_check cdc [expr {[llength $hits] == 0}] \
  "[expr {[llength $hits] ? "[llength $hits] unwaived critical lines in the new cells, first: [lindex $hits 0]" : "no unwaived critical crossing in the new cells"}]; [llength $waived] waived (argus_chain_constr.xdc, argus_flags_constr.xdc); $other critical outside the new cells (ADI's, compare with the baseline build)"

# ---------------------------------------------------------------- timing
report_timing_summary -max_paths 20 -file [file join $out timing.rpt]
# routed: every routable net fully routed, none with errors (a routed design's
# report has no "unrouted nets" line at all)
set rs [report_route_status -return_string]
set routed [expr {[regexp {# of routable nets[^:]*:\s*(\d+)} $rs -> nr] &&
                  [regexp {# of fully routed nets[^:]*:\s*(\d+)} $rs -> nf] &&
                  [regexp {# of nets with routing errors[^:]*:\s*(\d+)} $rs -> ne] &&
                  $nr > 0 && $nf == $nr && $ne == 0}]
set ws [get_property SLACK [get_timing_paths -setup -max_paths 1]]
set wh [get_property SLACK [get_timing_paths -hold -max_paths 1]]
set det "[expr {$routed ? "routed" : "placed (estimate; hold not judged before routing)"}]: WNS $ws ns, WHS $wh ns"
foreach clk {rx_0_clk clk_div_sel_0_s clk_div_sel_1_s clk_pl_0 clk_pl_1} {
  set p [get_timing_paths -quiet -setup -max_paths 1 -to [get_clocks -quiet $clk]]
  if {$p ne ""} { append det ", $clk [get_property SLACK $p]" }
}
report_check timing [expr {$ws >= 0 && (!$routed || $wh >= 0)}] $det

# ---------------------------------------------------------------- util
report_utilization -file [file join $out utilization.rpt]
report_utilization -hierarchical -hierarchical_depth 3 -file [file join $out utilization_hier.rpt]
proc util_of {args} {
  set r [report_utilization {*}$args -return_string]
  set v {}
  foreach k {{CLB LUTs} {CLB Registers} {Block RAM Tile} {DSPs}} {
    if {[regexp "\\|\\s*$k\\s*\\|\\s*(\[0-9.\]+)" $r -> n]} { lappend v $n } else { lappend v 0 }
  }
  return $v
}
set u {}
set tot [util_of]
set cells [get_cells -quiet -hier -filter "NAME =~ */system_i/rx_chain || NAME =~ */system_i/tx_chain \
  || NAME =~ */system_i/*_iq_ctrl || NAME =~ */system_i/*_fir_ctrl || NAME =~ */system_i/*_phase_ctrl \
  || NAME =~ */system_i/argus_flags"]
set nu [util_of -cells $cells]
foreach name {LUTs registers BRAM36 DSPs} t $tot n $nu { lappend u "$name $t ($n in the 9 new cells)" }
puts "info   util    [join $u {, }]; Arch section 9: about 54,000 LUTs, 80,000 registers, 237.5 BRAM36, 333 DSPs"

set ok [expr {[lsearch $results 0] < 0}]
puts "RESULT: [expr {$ok ? "PASS" : "FAIL"}]"
