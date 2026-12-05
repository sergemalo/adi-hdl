# ARGUS-121 (RnP): clock-crossing constraints of the two chains, the AXI
# controllers' outputs (s_axi_aclk, 100 MHz) into rx_chain (divclk) and
# tx_chain (l_clk). Arch section 4 (Serge, 2026-11-30): scoped constraints,
# no whole-group asynchronous declaration. argus_flags has its own file
# (argus_flags_constr.xdc).
#
# Block-design cell names, from projects/fmcomms5/zcu102/system_bd.tcl:
# rx_chain, tx_chain, {rx,tx}_{iq,fir,phase}_ctrl. Implementation only (the
# cells exist once the design is linked); no -quiet, so a pattern that
# matches nothing is a critical warning.
#
#   - each control level (IQO's enable, mode, hold; FIR's and PHASE's bank
#     select) crosses through a 2-FF synchronizer (ASYNC_REG in the RTL):
#     false path into the first stage;
#   - the value buses (IQO's DC and seeds, FIR's coefficients and coeff_frac,
#     PHASE's a, b) are quasi-static: written into the inactive bank (or
#     before IQO is switched on), then made live by a synchronized level.
#     Datapath-only max delay of one destination period: 4 ns into l_clk,
#     8 ns into divclk (its 1R1T period; 16 ns at 2R2T). The false path above
#     takes precedence on the synchronizers' first stages.

set_false_path -to [get_cells -hier -filter { \
  (NAME =~ *rx_chain/*i_iqo/*_meta_reg*   || NAME =~ *tx_chain/*i_iqo/*_meta_reg*   || \
   NAME =~ *rx_chain/*i_fir/sel_meta_reg*   || NAME =~ *tx_chain/*i_fir/sel_meta_reg*   || \
   NAME =~ *rx_chain/*i_phase/sel_meta_reg* || NAME =~ *tx_chain/*i_phase/sel_meta_reg*) && IS_SEQUENTIAL}]

set_max_delay -datapath_only 8.000 \
  -from [get_cells -hier -filter { \
    (NAME =~ *rx_iq_ctrl/* || NAME =~ *rx_fir_ctrl/* || NAME =~ *rx_phase_ctrl/*) && IS_SEQUENTIAL}] \
  -to   [get_cells -hier -filter { \
    NAME =~ *rx_chain/* && IS_PRIMITIVE && (IS_SEQUENTIAL || PRIMITIVE_GROUP == ARITHMETIC)}]

set_max_delay -datapath_only 4.000 \
  -from [get_cells -hier -filter { \
    (NAME =~ *tx_iq_ctrl/* || NAME =~ *tx_fir_ctrl/* || NAME =~ *tx_phase_ctrl/*) && IS_SEQUENTIAL}] \
  -to   [get_cells -hier -filter { \
    NAME =~ *tx_chain/* && IS_PRIMITIVE && (IS_SEQUENTIAL || PRIMITIVE_GROUP == ARITHMETIC)}]

# CDC waivers (Serge, 2026-12-05). report_cdc cannot see the bank and
# enable protocol above, so it lists the value buses as critical: IQO's DC and
# seeds into flip-flops (CDC-1 one bit, CDC-4 a bus) and PHASE's a, b straight
# into the rotator's DSP A port (CDC-13, CDC-14: no register stage). Each
# waiver names one rule, its controller's registers as source and that
# chain's own destinations, so any other new crossing stays critical.
# Vivado takes one ID per waiver.

create_waiver -type CDC -id CDC-1 -user RnP -description {ARGUS-121: IQO DC/seed, quasi-static, Arch section 4} \
  -from [get_pins -hier -filter {NAME =~ */rx_iq_ctrl/inst/up_dc_reg*/C || NAME =~ */rx_iq_ctrl/inst/up_seed_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */rx_chain/inst/i_iqo/dc_r_reg*/D || NAME =~ */rx_chain/inst/i_iqo/seed_r_reg*/D}]
create_waiver -type CDC -id CDC-4 -user RnP -description {ARGUS-121: IQO DC/seed, quasi-static, Arch section 4} \
  -from [get_pins -hier -filter {NAME =~ */rx_iq_ctrl/inst/up_dc_reg*/C || NAME =~ */rx_iq_ctrl/inst/up_seed_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */rx_chain/inst/i_iqo/dc_r_reg*/D || NAME =~ */rx_chain/inst/i_iqo/seed_r_reg*/D}]
create_waiver -type CDC -id CDC-1 -user RnP -description {ARGUS-121: IQO DC/seed, quasi-static, Arch section 4} \
  -from [get_pins -hier -filter {NAME =~ */tx_iq_ctrl/inst/up_dc_reg*/C || NAME =~ */tx_iq_ctrl/inst/up_seed_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */tx_chain/inst/i_iqo/dc_r_reg*/D || NAME =~ */tx_chain/inst/i_iqo/seed_r_reg*/D}]
create_waiver -type CDC -id CDC-4 -user RnP -description {ARGUS-121: IQO DC/seed, quasi-static, Arch section 4} \
  -from [get_pins -hier -filter {NAME =~ */tx_iq_ctrl/inst/up_dc_reg*/C || NAME =~ */tx_iq_ctrl/inst/up_seed_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */tx_chain/inst/i_iqo/dc_r_reg*/D || NAME =~ */tx_chain/inst/i_iqo/seed_r_reg*/D}]

create_waiver -type CDC -id CDC-13 -user RnP -description {ARGUS-121: PHASE a/b bank, inactive until selected, Arch section 4} \
  -from [get_pins -hier -filter {NAME =~ */rx_phase_ctrl/inst/c?_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */rx_chain/inst/i_phase/*u_rot/*DSP_A_B_DATA_INST/* && BUS_NAME == A && DIRECTION == IN}]
create_waiver -type CDC -id CDC-14 -user RnP -description {ARGUS-121: PHASE a/b bank, inactive until selected, Arch section 4} \
  -from [get_pins -hier -filter {NAME =~ */rx_phase_ctrl/inst/c?_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */rx_chain/inst/i_phase/*u_rot/*DSP_A_B_DATA_INST/* && BUS_NAME == A && DIRECTION == IN}]
create_waiver -type CDC -id CDC-13 -user RnP -description {ARGUS-121: PHASE a/b bank, inactive until selected, Arch section 4} \
  -from [get_pins -hier -filter {NAME =~ */tx_phase_ctrl/inst/c?_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */tx_chain/inst/i_phase/*u_rot/*DSP_A_B_DATA_INST/* && BUS_NAME == A && DIRECTION == IN}]
create_waiver -type CDC -id CDC-14 -user RnP -description {ARGUS-121: PHASE a/b bank, inactive until selected, Arch section 4} \
  -from [get_pins -hier -filter {NAME =~ */tx_phase_ctrl/inst/c?_reg*/C}] \
  -to   [get_pins -hier -filter {NAME =~ */tx_chain/inst/i_phase/*u_rot/*DSP_A_B_DATA_INST/* && BUS_NAME == A && DIRECTION == IN}]
