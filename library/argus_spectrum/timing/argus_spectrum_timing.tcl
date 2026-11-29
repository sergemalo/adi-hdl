# ARGUS-93: out-of-context synth + place + route for the ZCU102 part at
# 4.00 ns (sys_250m_clk), then the routed netlist re-timed at 2.00 ns as a
# negative control. TOP argus_spectrum_fft: window, FFT 64K BFP, packetizer.
# TOP argus_spectrum: the whole block, with l_clk at 4.069 ns (245.76 MHz,
# 4 x 61.44 MSPS) and argus_spectrum_constr.xdc. Called by
# run_argus_spectrum_timing.sh.
#   vivado -mode batch -source argus_spectrum_timing.tcl -tclargs LIBDIR [LOG2N [TOP]]
set L [lindex $argv 0]
set log2n [expr {[llength $argv] > 1 ? [lindex $argv 1] : 16}]
set top [expr {[llength $argv] > 2 ? [lindex $argv 2] : "argus_spectrum_fft"}]
set LIB [file dirname $L]
set part xczu9eg-ffvb1156-2-e
create_project -in_memory -part $part
set xfft_ip_dir [list -dir [pwd]/ip]
file mkdir [pwd]/ip
source $L/argus_spectrum_xfft_ip.tcl
generate_target all [get_ips argus_spectrum_xfft]
synth_ip [get_ips argus_spectrum_xfft]
read_verilog $L/argus_spectrum_fft.v
if {$top eq "argus_spectrum"} {
  read_verilog [list $LIB/util_cdc/sync_bits.v $LIB/util_cdc/sync_event.v $LIB/util_cdc/sync_gray.v \
    $LIB/util_cdc/sync_data.v $LIB/common/up_axi.v $L/argus_spectrum_status.v \
    $LIB/common/ad_mem.v $LIB/util_axis_fifo/util_axis_fifo_address_generator.v \
    $LIB/util_axis_fifo/util_axis_fifo.v $L/argus_spectrum_capture.v $L/argus_spectrum.v]
}
synth_design -top $top -part $part -mode out_of_context \
  -generic LOG2N=$log2n -generic WIN_FILE=\"$L/hann_q$log2n.mem\"
create_clock -name sys_250m_clk -period 4.000 [get_ports clk]
if {$top eq "argus_spectrum"} {
  create_clock -name l_clk -period 4.069 [get_ports l_clk]
  create_clock -name s_axi_aclk -period 10.000 [get_ports s_axi_aclk] ;# sys_cpu_clk
  read_xdc $L/argus_spectrum_constr.xdc
}
opt_design
place_design
phys_opt_design
route_design
report_utilization -file util.rpt
report_utilization -hierarchical -file util_hier.rpt
report_timing_summary -max_paths 10 -file timing_4ns.rpt
check_timing -file check_timing.rpt
proc bram {filter} {
  set b36 [llength [get_cells -quiet -hier -filter "REF_NAME=~RAMB36* && $filter"]]
  set b18 [llength [get_cells -quiet -hier -filter "REF_NAME=~RAMB18* && $filter"]]
  return [expr {$b36 + $b18 / 2.0}]
}
set fft [expr {$top eq "argus_spectrum" ? "i_fft/" : ""}]
puts "RESULT_BRAM36 [bram {NAME=~*}]"
puts "RESULT_BRAM36_WINDOW [bram "NAME=~${fft}* && NAME!~${fft}i_xfft/*"]"
puts "RESULT_DSP [llength [get_cells -hier -filter {REF_NAME==DSP48E2}]]"
puts "RESULT_DSP_WINDOW [llength [get_cells -hier -filter "REF_NAME==DSP48E2 && NAME=~${fft}* && NAME!~${fft}i_xfft/*"]]"
if {$top eq "argus_spectrum"} {
  puts "RESULT_BRAM36_BUFFER [bram {NAME=~i_capture/g_bank*}]"
  puts "RESULT_BRAM36_FIFOS [bram {NAME=~i_capture/i_*}]"
  report_cdc -details -file cdc.rpt
  report_clock_interaction -file clock_interaction.rpt
  set crit 0
  foreach line [split [report_cdc -return_string] "\n"] {
    if {[regexp {^\s*CDC-\d+\s+Critical\s+(\d+)} $line -> c]} { incr crit $c }
  }
  puts "RESULT_CDC_CRITICAL $crit"
}
puts "RESULT_LUT_CELLS [llength [get_cells -hier -filter {REF_NAME=~LUT*}]]"
puts "RESULT_WNS_4NS [get_property SLACK [get_timing_paths -max_paths 1 -setup]]"
puts "RESULT_WHS_4NS [get_property SLACK [get_timing_paths -max_paths 1 -hold]]"
create_clock -name sys_250m_clk -period 2.000 [get_ports clk]
report_timing_summary -max_paths 3 -file timing_2ns_negctl.rpt
puts "RESULT_WNS_2NS [get_property SLACK [get_timing_paths -max_paths 1 -setup]]"
