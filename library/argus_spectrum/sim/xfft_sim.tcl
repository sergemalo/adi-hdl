# ARGUS-93: generate argus_spectrum_xfft's simulation model in the cwd.
#   vivado -mode batch -source xfft_sim.tcl -tclargs LOG2N IP_TCL [ROUNDING]
set log2n [lindex $argv 0]
if {[llength $argv] > 2} { set xfft_rounding [lindex $argv 2] }
set xfft_ip_dir [list -dir [pwd]/ip]
file mkdir [pwd]/ip
create_project -in_memory -part xczu9eg-ffvb1156-2-e
source [lindex $argv 1]
generate_target simulation [get_ips argus_spectrum_xfft]
export_simulation -of_objects [get_ips argus_spectrum_xfft] -simulator xsim -directory [pwd]/export -force
