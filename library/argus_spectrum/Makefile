####################################################################################
## ARGUS-93 (RnP): argus_spectrum, in the format of the ADI library Makefiles.
####################################################################################

LIBRARY_NAME := argus_spectrum

GENERIC_DEPS += ../common/up_axi.v
GENERIC_DEPS += argus_spectrum.v
GENERIC_DEPS += argus_spectrum_capture.v
GENERIC_DEPS += argus_spectrum_fft.v
GENERIC_DEPS += argus_spectrum_status.v
GENERIC_DEPS += hann_q16.mem

XILINX_DEPS += argus_spectrum_constr.xdc
XILINX_DEPS += argus_spectrum_ip.tcl
XILINX_DEPS += argus_spectrum_xfft_ip.tcl

XILINX_LIB_DEPS += util_axis_fifo
XILINX_LIB_DEPS += util_cdc

include ../scripts/library.mk
