# ARGUS-121: driven by timing/datapath_trial.sh, in projects/fmcomms5/zcu102_trial.
set jobs [lindex $argv 0]
set src [file normalize [file join [pwd] .. zcu102]]
source system_project.tcl

launch_runs -jobs $jobs [get_runs system_*_synth_1] synth_1
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
  puts "TRIAL synthesis failed"
  exit 2
}
open_run synth_1 -name synth_1
report_timing_summary -file trial/timing_synth.rpt

opt_design
report_drc -file trial/drc_opt.rpt
set drc [get_drc_violations -quiet -filter {SEVERITY == Error}]
set rules [expr {[llength $drc] ? [lsort -unique [get_property NAME $drc]] : ""}]
puts "TRIAL DRC errors after opt_design: [llength $drc] $rules"

if {[catch {place_design} err]} {
  puts "TRIAL place_design failed: $err"
  exit 2
}
puts "TRIAL place_design completed"
write_checkpoint -force trial/placed.dcp

set argv {}
cd trial
source [file join $src timing check_datapath_build.tcl]
