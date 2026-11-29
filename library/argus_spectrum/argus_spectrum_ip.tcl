# ARGUS-93 (RnP): packs argus_spectrum as an IP of the ADI library (RnP
# docs/spec/spectrum.md). Built by `make` in this folder, or by a project's
# Makefile through LIB_DEPS.
#
# The Xilinx FFT core is generated into the IP, as util_fir_int does with
# its FIR core. It is generated at 64K points, so LOG2N is fixed at 16 here:
# another N means another $log2n below, the window file to match, and a
# new package.
#
# The constraints (argus_spectrum_constr.xdc) are processed late: they take
# the clocks' periods from the clocks the design defines on clk and l_clk.
#
# s_axi: the read-only status (argus_spectrum_status.v), inferred by
# adi_ip_properties as on ADI's cores.

source ../../scripts/adi_env.tcl
source $ad_hdl_dir/library/scripts/adi_ip_xilinx.tcl

adi_ip_create argus_spectrum

set log2n 16
source argus_spectrum_xfft_ip.tcl
generate_target {all} [get_files argus_spectrum.srcs/sources_1/ip/argus_spectrum_xfft/argus_spectrum_xfft.xci]

adi_ip_files argus_spectrum [list \
  "$ad_hdl_dir/library/common/up_axi.v" \
  "argus_spectrum_status.v" \
  "argus_spectrum_capture.v" \
  "argus_spectrum_fft.v" \
  "argus_spectrum.v" \
  "hann_q16.mem" \
  "argus_spectrum_constr.xdc" ]

adi_ip_properties argus_spectrum

adi_ip_add_core_dependencies [list \
  analog.com:$VIVADO_IP_LIBRARY:util_axis_fifo:1.0 \
  analog.com:$VIVADO_IP_LIBRARY:util_cdc:1.0 \
]

set_property processing_order LATE [ipx::get_files argus_spectrum_constr.xdc \
  -of_objects [ipx::get_file_groups -of_objects [ipx::current_core] \
  -filter {NAME =~ *synthesis*}]]

set_property display_name "ARGUS spectrum" [ipx::current_core]
set_property description "RnP: windowed FFT of the 4 RX and 4 TX channels, packets to an axi_dmac" [ipx::current_core]

# LOG2N follows the FFT core generated above: not editable
set_property enablement_value false [ipx::get_user_parameters LOG2N -of_objects [ipx::current_core]]
set_property enablement_value false [ipx::get_user_parameters WIN_FILE -of_objects [ipx::current_core]]

adi_add_bus "m_axis" "master" \
  "xilinx.com:interface:axis_rtl:1.0" \
  "xilinx.com:interface:axis:1.0" \
  [list {"m_axis_ready" "TREADY"} \
    {"m_axis_valid" "TVALID"} \
    {"m_axis_data" "TDATA"}]
adi_add_bus_clock "clk" "m_axis" "rst" "slave" "slave"

ipx::infer_bus_interface l_clk xilinx.com:signal:clock_rtl:1.0 [ipx::current_core]

ipx::save_core [ipx::current_core]
