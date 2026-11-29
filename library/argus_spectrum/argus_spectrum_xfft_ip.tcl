# ARGUS-93: the Xilinx FFT v9.1 instance of argus_spectrum_fft.v, as module
# argus_spectrum_xfft (RnP docs/spec/spectrum.md 3.4). Source it in a
# project with $log2n set (16 in the build; 10 for the fast simulations).
# Convergent rounding: truncation biases every bin by about -0.9 LSB, which
# piles up next to DC (xsim, 2026-11-26). $xfft_rounding overrides it for
# the negative control only. aresetn: the core is reset with the block
# (argus_spectrum_fft.v, the configuration).
if {![info exists xfft_ip_dir]} { set xfft_ip_dir {} }
if {![info exists xfft_rounding]} { set xfft_rounding convergent_rounding }
create_ip -name xfft -vendor xilinx.com -library ip -version 9.1 -module_name argus_spectrum_xfft {*}$xfft_ip_dir
set_property -dict [list \
  CONFIG.transform_length [expr {1 << $log2n}] \
  CONFIG.implementation_options {radix_2_burst_io} \
  CONFIG.input_width {16} \
  CONFIG.phase_factor_width {16} \
  CONFIG.scaling_options {block_floating_point} \
  CONFIG.rounding_modes $xfft_rounding \
  CONFIG.output_ordering {natural_order} \
  CONFIG.throttle_scheme {nonrealtime} \
  CONFIG.target_clock_frequency {250} \
  CONFIG.aresetn {true} \
] [get_ips argus_spectrum_xfft]
