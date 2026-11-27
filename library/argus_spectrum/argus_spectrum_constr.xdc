# ARGUS-93 (RnP): clock-crossing constraints of argus_spectrum (clk =
# sys_250m_clk, l_clk = chip A's l_clk). Same pattern as ADI's
# axi_dmac_constr.ttcl:
#   - ASYNC_REG on every synchronizer stage of util_cdc;
#   - sync_bits and sync_event (reset, overflow flag, start and done events):
#     false path into their first stage; each carries one bit, or a toggle;
#   - sync_gray (the two util_axis_fifo pointers): at most one source
#     period, datapath only, so a gray code arrives with one bit changing.
# The capture buffer and the FIFOs' memories are block RAMs written on one
# clock and read on the other: no timing path crosses them.

set clk  [get_clocks -of_objects [get_ports clk]]
set lclk [get_clocks -of_objects [get_ports l_clk]]

set_property ASYNC_REG TRUE \
  [get_cells -quiet -hier *cdc_sync_stage1_reg*] \
  [get_cells -quiet -hier *cdc_sync_stage2_reg*]

set_false_path -quiet \
  -to [get_cells -quiet -hier *cdc_sync_stage1_reg* \
    -filter {(NAME =~ *i_rst_sync* || NAME =~ *i_ovf_sync* || NAME =~ *i_start_rx_sync* || NAME =~ *i_start_tx_sync* || NAME =~ *i_done_sync*) && IS_SEQUENTIAL}]

set fifo_sync [get_cells -quiet -hier *cdc_sync_stage1_reg* \
  -filter {(NAME =~ *i_ch0_fifo* || NAME =~ *i_stamp_fifo*) && IS_SEQUENTIAL}]
set_max_delay -quiet -datapath_only -from $lclk -to $fifo_sync [get_property -min PERIOD $lclk]
set_max_delay -quiet -datapath_only -from $clk  -to $fifo_sync [get_property -min PERIOD $clk]
