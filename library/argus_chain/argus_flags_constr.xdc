# ARGUS-118, ARGUS-119 (RnP): clock-crossing constraints of argus_flags (s_axi_aclk,
# rx_clk = divclk, tx_clk = l_clk). Same pattern as argus_spectrum_constr.xdc
# and ADI's axi_dmac_constr.ttcl. Not yet run through a build: the block
# design that instantiates argus_flags reads this file and its timing report
# confirms it.
#   - ASYNC_REG on every synchronizer stage;
#   - sync_bits (the clear toggles, AXI to rx_clk and tx_clk) and the toggles
#     inside sync_data: false path into their first stage, one bit each;
#   - sync_data (the RX and TX snapshots to s_axi_aclk): its held word into
#     out_data is a false path; the handshake loads out_data only once the
#     word has settled;
#   - a clear's mask (s_axi_aclk) into the sticky bits (rx_clk, tx_clk), and
#     the arm's TX_CHK_LENGTH (ARGUS-119) into tx_chk_length (tx_clk): false
#     path; each is held from before its toggle is sent until the source
#     domain answers, so it has settled two source clocks before use.

set_property ASYNC_REG TRUE \
  [get_cells -quiet -hier -filter {NAME =~ *i_afl_*cdc_sync_stage1_reg* || NAME =~ *i_afl_*cdc_sync_stage2_reg*}]

set_false_path -quiet \
  -to [get_cells -quiet -hier -filter {NAME =~ *i_afl_*cdc_sync_stage1_reg* && IS_SEQUENTIAL}]

set_false_path -quiet \
  -from [get_cells -quiet -hier -filter {NAME =~ *i_afl_*_sync/cdc_hold_reg*}] \
  -to   [get_cells -quiet -hier -filter {NAME =~ *i_afl_*_sync/out_data_reg*}]

set_false_path -quiet \
  -from [get_cells -quiet -hier -filter {NAME =~ *i_afl_*_sat_req/mask_reg*}]

set_false_path -quiet \
  -from [get_cells -quiet -hier -filter {NAME =~ *i_afl_tx_chk_req/dout_reg*}]
