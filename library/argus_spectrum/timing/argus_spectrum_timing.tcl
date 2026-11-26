# ARGUS-93: out-of-context synth + place + route of argus_spectrum_fft
# (window, FFT 64K BFP, packetizer) for the ZCU102 part at 4.00 ns
# (sys_250m_clk), then the routed netlist re-timed at 2.00 ns as a negative
# control. Called by run_argus_spectrum_timing.sh.
#   vivado -mode batch -source argus_spectrum_timing.tcl -tclargs LIBDIR [LOG2N]
set L [lindex $argv 0]
set log2n [expr {[llength $argv] > 1 ? [lindex $argv 1] : 16}]
set part xczu9eg-ffvb1156-2-e
create_project -in_memory -part $part
set xfft_ip_dir [list -dir [pwd]/ip]
file mkdir [pwd]/ip
source $L/argus_spectrum_xfft_ip.tcl
generate_target all [get_ips argus_spectrum_xfft]
synth_ip [get_ips argus_spectrum_xfft]
read_verilog $L/argus_spectrum_fft.v
synth_design -top argus_spectrum_fft -part $part -mode out_of_context \
  -generic LOG2N=$log2n -generic WIN_FILE=\"$L/hann_q$log2n.mem\"
create_clock -name sys_250m_clk -period 4.000 [get_ports clk]
opt_design
place_design
phys_opt_design
route_design
report_utilization -file util.rpt
report_utilization -hierarchical -file util_hier.rpt
report_timing_summary -max_paths 10 -file timing_4ns.rpt
check_timing -file check_timing.rpt
set b36 [llength [get_cells -hier -filter {REF_NAME=~RAMB36*}]]
set b18 [llength [get_cells -hier -filter {REF_NAME=~RAMB18*}]]
set w36 [llength [get_cells -hier -filter {REF_NAME=~RAMB36* && NAME!~i_xfft/*}]]
set w18 [llength [get_cells -hier -filter {REF_NAME=~RAMB18* && NAME!~i_xfft/*}]]
puts "RESULT_BRAM36 [expr {$b36 + $b18 / 2.0}]"
puts "RESULT_BRAM36_WINDOW [expr {$w36 + $w18 / 2.0}]"
puts "RESULT_DSP [llength [get_cells -hier -filter {REF_NAME==DSP48E2}]]"
puts "RESULT_DSP_WINDOW [llength [get_cells -hier -filter {REF_NAME==DSP48E2 && NAME!~i_xfft/*}]]"
puts "RESULT_LUT_CELLS [llength [get_cells -hier -filter {REF_NAME=~LUT*}]]"
puts "RESULT_WNS_4NS [get_property SLACK [get_timing_paths -max_paths 1 -setup]]"
puts "RESULT_WHS_4NS [get_property SLACK [get_timing_paths -max_paths 1 -hold]]"
create_clock -name sys_250m_clk -period 2.000 [get_ports clk]
report_timing_summary -max_paths 3 -file timing_2ns_negctl.rpt
puts "RESULT_WNS_2NS [get_property SLACK [get_timing_paths -max_paths 1 -setup]]"
