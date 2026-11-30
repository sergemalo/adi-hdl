###############################################################################
## Copyright (C) 2017-2023, 2026 Analog Devices, Inc. All rights reserved.
## Short identifier: ADIBSD
##
## Redistribution and use in source and binary forms, with or without modification,
## are permitted provided that the following conditions are met:
##     - Redistributions of source code must retain the above copyright
##       notice, this list of conditions and the following disclaimer.
##     - Redistributions in binary form must reproduce the above copyright
##       notice, this list of conditions and the following disclaimer in
##       the documentation and/or other materials provided with the
##       distribution.
##     - Neither the name of Analog Devices, Inc. nor the names of its
##       contributors may be used to endorse or promote products derived
##       from this software without specific prior written permission.
##     - The use of this software may or may not infringe the patent rights
##       of one or more patent holders. This license does not release you
##       from the requirement that you obtain separate licenses from these
##       patent holders to use this software.
##     - Use of the software either in source or binary form, must be run
##       on or directly connected to an Analog Devices Inc. component.
##
## THIS SOFTWARE IS PROVIDED BY ANALOG DEVICES "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES,
## INCLUDING, BUT NOT LIMITED TO, NON-INFRINGEMENT, MERCHANTABILITY AND FITNESS FOR A
## PARTICULAR PURPOSE ARE DISCLAIMED.
##
## IN NO EVENT SHALL ANALOG DEVICES BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
## EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, INTELLECTUAL PROPERTY
## RIGHTS, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR
## BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
## STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF
## THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
###############################################################################

source $ad_hdl_dir/projects/common/zcu102/zcu102_system_bd.tcl

# RnP P2: PS-GTR lanes 0-3 -> PCIe Gen2 x4 Root Port. Frees DP (lane 1), USB3_0 (lane 2), SATA (lane 3).
# USB0 stays as USB 2.0 on MIO 52..63. Property names/values from ps8_gtr_props.txt (P2.0).
set_property -dict [list \
  CONFIG.PSU__DISPLAYPORT__PERIPHERAL__ENABLE {0} \
  CONFIG.PSU__DPAUX__PERIPHERAL__ENABLE {0} \
  CONFIG.PSU__SATA__PERIPHERAL__ENABLE {0} \
  CONFIG.PSU__USB3_0__PERIPHERAL__ENABLE {0} \
  CONFIG.PSU__PCIE__MAXIMUM_LINK_WIDTH {x4} \
  CONFIG.PSU__PCIE__LANE1__ENABLE {1} CONFIG.PSU__PCIE__LANE1__IO {GT Lane1} \
  CONFIG.PSU__PCIE__LANE2__ENABLE {1} CONFIG.PSU__PCIE__LANE2__IO {GT Lane2} \
  CONFIG.PSU__PCIE__LANE3__ENABLE {1} CONFIG.PSU__PCIE__LANE3__IO {GT Lane3} \
] [get_bd_cells sys_ps8]

source ../common/fmcomms5_bd.tcl
source $ad_hdl_dir/projects/scripts/adi_pd.tcl

#system ID
ad_ip_parameter axi_sysid_0 CONFIG.ROM_ADDR_BITS 9
ad_ip_parameter rom_sys_0 CONFIG.PATH_TO_FILE "$mem_init_sys_file_path/mem_init_sys.txt"
ad_ip_parameter rom_sys_0 CONFIG.ROM_ADDR_BITS 9

# RnP: the custom string names what the bitstream adds, so RnP's tools can
# tell it before reading a register that only it has (ARGUS-93: the spectrum
# block's status at 0x7C460000).
sysid_gen_sys_init_file "rnp:spectrum-status"

ad_ip_parameter axi_ad9361_0 CONFIG.ADC_INIT_DELAY 8
ad_ip_parameter axi_ad9361_0 CONFIG.DELAY_REFCLK_FREQUENCY 500
ad_ip_parameter axi_ad9361_1 CONFIG.ADC_INIT_DELAY 8
ad_ip_parameter axi_ad9361_1 CONFIG.DELAY_REFCLK_FREQUENCY 500

# RnP ARGUS-108: no IDELAYCTRL in either core. Every RX input delay runs in
# COUNT mode (ad_data_in.v: DELAY_FORMAT default "COUNT"), and UG571 v1.16
# (IDELAYE3, DELAY_FORMAT): "When the DELAY_FORMAT is set to COUNT, the
# delay line is not calibrated ... Therefore, do not use an IDELAYCTRL
# component." With one, Vivado put both cores' IDELAYCTRLs in one I/O byte
# (BITSLICE_CONTROL_X0Y0/X0Y1, clock region X3Y0), in neither chip's bank,
# and chip B's never reported ready (ARGUS-91 board read; UG571: in a bank,
# used IDELAYCTRLs have a cascaded RDY and need their resets asserted at the
# same time, and here each core has its own). Not ready, up_delay_cntrl never
# loads ADC_INIT_DELAY on chip B, reads its delays as 0xFFFFFFFF and the
# interface-ok bit reads 0. With IODELAY_CTRL 0, ad_data_in.v ties
# delay_locked to 1 on both cores. system_constr_impl.xdc clears the delays'
# IODELAY_GROUP, or the placer's DRC PLIDC-1 stops the build.
ad_ip_parameter axi_ad9361_0 CONFIG.IODELAY_CTRL 0
ad_ip_parameter axi_ad9361_1 CONFIG.IODELAY_CTRL 0

ad_ip_parameter util_ad9361_divclk CONFIG.SIM_DEVICE ULTRASCALE

# RnP ARGUS-97: the RX and TX DMAs buffer 32 bursts of 2 KiB (64 KiB) instead of
# 8 x 128 B (1 KiB, the axi_dmac defaults fmcomms5_bd.tcl keeps). At 61.44 MSPS
# 2R2T (983 MB/s) 1 KiB rides out a memory stall of 0.9 us (RX) or 0.76 us (TX);
# on the board, with the CPU busy, RX lost 1-10 samples inside DMA blocks 15
# times in 60 s (r97_rung1e R4). 64 KiB rides out about 65 us
# (sim/run_dmac_stall_sims.sh). 2048 B is the AXI4 limit at 64 bits (256 beats);
# 32 is the largest FIFO_SIZE axi_dmac accepts.
foreach dma {axi_ad9361_adc_dma axi_ad9361_dac_dma} {
  ad_ip_parameter $dma CONFIG.FIFO_SIZE 32
  ad_ip_parameter $dma CONFIG.MAX_BYTES_PER_BURST 2048
}

# RnP ARGUS-93: the spectrum block (RnP docs/spec/spectrum.md) and its DMA.
# Taps, beside the existing connections: RX, both cores' ADC outputs before
# util_wfifo (12-bit samples, each core's own valid); TX, the data util_rfifo
# gives both cores, with each core's own valid (before DATA_SEL inside
# axi_ad9361). The block runs on sys_250m_clk, as the DMAs. spectrum_dma
# takes its 32-bit stream to memory through HPC1: the TX DMA there only
# reads, this one only writes. Not cyclic, no sync, default buffer
# (8 x 128 B): a memory stall only holds the stream back, and the block
# drops whole packets, counted, only when no transfer is queued.
ad_ip_instance argus_spectrum argus_spectrum
ad_connect sys_250m_clk argus_spectrum/clk
ad_connect sys_250m_reset argus_spectrum/rst
ad_connect axi_ad9361_0/l_clk argus_spectrum/l_clk

foreach {chip core} {a 0 b 1} {
  ad_connect axi_ad9361_$core/adc_valid_i0 argus_spectrum/adc_valid_$chip
  ad_connect axi_ad9361_$core/dac_valid_i0 argus_spectrum/dac_valid_$chip
  foreach {lane n} {i0 0 q0 1 i1 2 q1 3} {
    ad_connect axi_ad9361_$core/adc_data_$lane argus_spectrum/adc_data_${chip}_$lane
    ad_connect axi_ad9361_dac_fifo/dout_data_[expr {4 * $core + $n}] argus_spectrum/dac_data_${chip}_$lane
  }
}

ad_ip_instance axi_dmac spectrum_dma
ad_ip_parameter spectrum_dma CONFIG.DMA_TYPE_SRC 1
ad_ip_parameter spectrum_dma CONFIG.DMA_TYPE_DEST 0
ad_ip_parameter spectrum_dma CONFIG.CYCLIC 0
ad_ip_parameter spectrum_dma CONFIG.SYNC_TRANSFER_START 0
ad_ip_parameter spectrum_dma CONFIG.AXI_SLICE_SRC 0
ad_ip_parameter spectrum_dma CONFIG.AXI_SLICE_DEST 0
ad_ip_parameter spectrum_dma CONFIG.DMA_2D_TRANSFER 0
ad_ip_parameter spectrum_dma CONFIG.DMA_DATA_WIDTH_SRC 32
ad_ip_parameter spectrum_dma CONFIG.DMA_DATA_WIDTH_DEST 64
ad_ip_parameter spectrum_dma CONFIG.CACHE_COHERENT $CACHE_COHERENCY

ad_connect sys_250m_clk spectrum_dma/s_axis_aclk
ad_connect $sys_dma_resetn spectrum_dma/m_dest_axi_aresetn
ad_connect argus_spectrum/m_axis spectrum_dma/s_axis
ad_connect spectrum_dma/s_axis_xfer_req argus_spectrum/xfer_req

ad_cpu_interconnect 0x7C440000 spectrum_dma
ad_mem_hpc1_interconnect $sys_dma_clk spectrum_dma/m_dest_axi
ad_cpu_interrupt ps-11 mb-11 spectrum_dma/irq

# The block's read-only status (spec 3.7): AXI-Lite on the CPU interconnect,
# 128 KB after spectrum_dma as the DMAs are spaced.
ad_cpu_interconnect 0x7C460000 argus_spectrum
