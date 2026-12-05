# ARGUS-118, ARGUS-119 (RnP): clock-crossing constraints of argus_flags (s_axi_aclk,
# rx_clk = divclk, tx_clk = l_clk). Same pattern as argus_spectrum_constr.xdc
# and ADI's axi_dmac_constr.ttcl. Run through the ARGUS-121 placement trial;
# the block design reads this file (implementation only) and
# timing/check_datapath_build.tcl checks it.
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

# CDC waivers (ARGUS-121, Serge, 2026-12-05): report_cdc cannot see the
# mask's handshake above and lists mask -> sticky bits as critical (CDC-4,
# or CDC-1 per bit). Scoped to each direction's own mask and sticky bits.
create_waiver -type CDC -id CDC-1 -user RnP -description {ARGUS-121: argus_flags clear mask, held across its handshake} \
  -from [get_pins -hier -filter {NAME =~ */argus_flags/inst/i_afl_rx_sat_req/mask_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */argus_flags/inst/rx_sat_reg*/D}]
create_waiver -type CDC -id CDC-4 -user RnP -description {ARGUS-121: argus_flags clear mask, held across its handshake} \
  -from [get_pins -hier -filter {NAME =~ */argus_flags/inst/i_afl_rx_sat_req/mask_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */argus_flags/inst/rx_sat_reg*/D}]
create_waiver -type CDC -id CDC-1 -user RnP -description {ARGUS-121: argus_flags clear mask, held across its handshake} \
  -from [get_pins -hier -filter {NAME =~ */argus_flags/inst/i_afl_tx_sat_req/mask_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */argus_flags/inst/tx_sat_reg*/D}]
create_waiver -type CDC -id CDC-4 -user RnP -description {ARGUS-121: argus_flags clear mask, held across its handshake} \
  -from [get_pins -hier -filter {NAME =~ */argus_flags/inst/i_afl_tx_sat_req/mask_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */argus_flags/inst/tx_sat_reg*/D}]
