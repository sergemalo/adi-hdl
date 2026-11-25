# ARGUS-92: out-of-context synth + place + route of tx_cal_top (CRPA fir_bank
# 21 taps -> phase_bank) for the ZCU102 part, timed at l_clk's 4.00 ns
# (rx_clk_in in system_constr.xdc), then the same routed netlist re-timed at
# 2.00 ns as a negative control. Called by run_tx_cal_timing.sh.
#   vivado -mode batch -source tx_cal_timing.tcl -tclargs <CRPA source dir>
set S [lindex $argv 0]
read_verilog [list $S/chan_delay.v $S/fir_i0.v $S/fir_bank.v $S/phase_rot.v $S/phase_bank.v \
  [file join [file dirname [info script]] tx_cal_top.v]]
synth_design -top tx_cal_top -part xczu9eg-ffvb1156-2-e -mode out_of_context
create_clock -name l_clk -period 4.000 [get_ports clk]
# Coefficient and bank-select ports come from the AXI clock domain:
# asynchronous, not timed (CRPA: set_clock_groups -asynchronous).
opt_design
place_design
phys_opt_design
route_design
report_utilization -file util.rpt
report_timing_summary -max_paths 10 -file timing_4ns.rpt
report_timing -max_paths 5 -sort_by slack -file worst_4ns.rpt
check_timing -file check_timing.rpt
puts "RESULT_DSP_FIR [expr {[llength [get_cells -hier -filter {REF_NAME=~DSP* && NAME=~u_fir/*}]] / 9}]"
puts "RESULT_DSP_PHASE [expr {[llength [get_cells -hier -filter {REF_NAME=~DSP* && NAME=~u_ph/*}]] / 9}]"
puts "RESULT_WNS_4NS [get_property SLACK [get_timing_paths -max_paths 1 -setup]]"
puts "RESULT_WHS_4NS [get_property SLACK [get_timing_paths -max_paths 1 -hold]]"
create_clock -name l_clk -period 2.000 [get_ports clk]
report_timing_summary -max_paths 3 -file timing_2ns_negctl.rpt
puts "RESULT_WNS_2NS [get_property SLACK [get_timing_paths -max_paths 1 -setup]]"
