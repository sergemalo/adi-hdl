`timescale 1ns/1ps
// rx_chain -- RnP's RX chain on divclk (ARGUS-121; RnP FPGA architecture,
// section 2): util_wfifo's 8 output lanes go through, in order,
//
//   rx_shift_clip      {din[11:0], 4'b0} and ADC clip detection (section 5);
//                      wiring and counters, no latency
//   iq_override        IQO: passthrough when idle, or DC / LFSR per lane
//   fir_bank           lane n advances on util_wfifo dout_valid_n
//   phase_bank         valid_in from dout_valid_0, valid_out unused: it runs
//                      free (section 2: util_wfifo's valid has no gap at 2R2T)
//
// and leave on dout_0..7 for util_cpack2's fifo_wr_data_0..7, whose
// fifo_wr_en and enables stay util_wfifo's (CRPA fmcomms5_bd.tcl:215-239).
// Lane k = channel k/2, I for even k, Q for odd.
//
// Wiring only: no logic of its own. The modules are rx_shift_clip (ARGUS-116)
// and CRPA's sources in library/argus_crpa, unmodified (plan D1); the AXI
// controllers (axi_iq_ctrl, axi_fir_ctrl, axi_phase_ctrl) and argus_flags
// stay separate block-design cells, as for tx_chain.
//
// Fault variants, for the D.8 bench's negative controls only:
//   RX_CHAIN_FAULT_SWAP23      lanes 2 and 3 swapped at IQO's input
//   RX_CHAIN_FAULT_LANE_DELAY  lane 5 one beat late at IQO's input
//   RX_CHAIN_FAULT_NO_SHIFT    rx_shift_clip bypassed: util_wfifo's word
//                              straight into IQO

module rx_chain #(
  parameter NUM_COEFF   = 21,
  parameter COEFF_WIDTH = 18
) (
  input  wire          clk,                       // divclk

  // util_wfifo: dout_valid_n, dout_data_n
  input  wire          valid_0, valid_1, valid_2, valid_3,
  input  wire          valid_4, valid_5, valid_6, valid_7,
  input  wire [15:0]   data_0, data_1, data_2, data_3,
  input  wire [15:0]   data_4, data_5, data_6, data_7,

  // clip detection, to and from argus_flags
  input  wire          clip_clear,
  output wire [7:0]    clip_flag,
  output wire [255:0]  clip_count_flat,

  // IQO, from axi_iq_ctrl
  input  wire          iqo_override_en,
  input  wire          iqo_pattern_mode,
  input  wire          iqo_pattern_hold,
  input  wire [127:0]  iqo_dc_flat,
  input  wire [127:0]  iqo_seed_flat,

  // FIR, from axi_fir_ctrl
  input  wire [8*NUM_COEFF*COEFF_WIDTH-1:0] fir_coeff_flat0,
  input  wire [8*NUM_COEFF*COEFF_WIDTH-1:0] fir_coeff_flat1,
  input  wire          fir_active_sel,
  input  wire [4:0]    fir_coeff_frac,

  // PHASE, from axi_phase_ctrl
  input  wire          phs_active_sel,
  input  wire [4:0]    phs_coeff_frac,
  input  wire [4*COEFF_WIDTH-1:0] phs_a_bank0,
  input  wire [4*COEFF_WIDTH-1:0] phs_b_bank0,
  input  wire [4*COEFF_WIDTH-1:0] phs_a_bank1,
  input  wire [4*COEFF_WIDTH-1:0] phs_b_bank1,

  // to util_cpack2 fifo_wr_data_*
  output wire [15:0]   dout_0, dout_1, dout_2, dout_3,
  output wire [15:0]   dout_4, dout_5, dout_6, dout_7,

  // per-lane saturation, to argus_flags rx_fir_sat_n, rx_phs_sat_n
  output wire          fir_sat_0, fir_sat_1, fir_sat_2, fir_sat_3,
  output wire          fir_sat_4, fir_sat_5, fir_sat_6, fir_sat_7,
  output wire          phs_sat_0, phs_sat_1, phs_sat_2, phs_sat_3,
  output wire          phs_sat_4, phs_sat_5, phs_sat_6, phs_sat_7
);

  // ------------------------------------------------------------ <<4, clip
  wire [15:0] sh_0, sh_1, sh_2, sh_3, sh_4, sh_5, sh_6, sh_7;

  rx_shift_clip i_shift (
    .clk (clk), .valid (valid_0), .clear (clip_clear),
    .din_0 (data_0), .din_1 (data_1), .din_2 (data_2), .din_3 (data_3),
    .din_4 (data_4), .din_5 (data_5), .din_6 (data_6), .din_7 (data_7),
    .dout_0 (sh_0), .dout_1 (sh_1), .dout_2 (sh_2), .dout_3 (sh_3),
    .dout_4 (sh_4), .dout_5 (sh_5), .dout_6 (sh_6), .dout_7 (sh_7),
    .clip_flag (clip_flag), .clip_count_flat (clip_count_flat));

  // ------------------------------------------------------------ IQO
  wire [15:0] in_0, in_1, in_2, in_3, in_4, in_5, in_6, in_7;
`ifdef RX_CHAIN_FAULT_NO_SHIFT
  assign {in_7, in_6, in_4, in_1, in_0} = {data_7, data_6, data_4, data_1, data_0};
  wire [15:0] pre_2 = data_2, pre_3 = data_3, pre_5 = data_5;
`else
  assign {in_7, in_6, in_4, in_1, in_0} = {sh_7, sh_6, sh_4, sh_1, sh_0};
  wire [15:0] pre_2 = sh_2, pre_3 = sh_3, pre_5 = sh_5;
`endif
`ifdef RX_CHAIN_FAULT_SWAP23
  assign in_2 = pre_3;
  assign in_3 = pre_2;
`else
  assign in_2 = pre_2;
  assign in_3 = pre_3;
`endif
`ifdef RX_CHAIN_FAULT_LANE_DELAY
  reg [15:0] late_5 = 16'd0;
  always @(posedge clk) if (valid_5) late_5 <= pre_5;
  assign in_5 = late_5;
`else
  assign in_5 = pre_5;
`endif

  wire [15:0] iqo_0, iqo_1, iqo_2, iqo_3, iqo_4, iqo_5, iqo_6, iqo_7;

  iq_override #(.DATA_WIDTH (16), .NUM_LANES (8)) i_iqo (
    .clk (clk), .valid (valid_0),
    .din_0 (in_0), .din_1 (in_1), .din_2 (in_2), .din_3 (in_3),
    .din_4 (in_4), .din_5 (in_5), .din_6 (in_6), .din_7 (in_7),
    .override_en (iqo_override_en), .pattern_mode (iqo_pattern_mode),
    .pattern_hold (iqo_pattern_hold), .dc_flat (iqo_dc_flat), .seed_flat (iqo_seed_flat),
    .dout_0 (iqo_0), .dout_1 (iqo_1), .dout_2 (iqo_2), .dout_3 (iqo_3),
    .dout_4 (iqo_4), .dout_5 (iqo_5), .dout_6 (iqo_6), .dout_7 (iqo_7));

  // ------------------------------------------------------------ FIR
  wire [15:0] fir_0, fir_1, fir_2, fir_3, fir_4, fir_5, fir_6, fir_7;

  fir_bank #(.NUM_COEFF (NUM_COEFF), .DATA_WIDTH (16), .COEFF_WIDTH (COEFF_WIDTH),
             .FRAC_WIDTH (5)) i_fir (
    .clk (clk),
    .valid_0 (valid_0), .valid_1 (valid_1), .valid_2 (valid_2), .valid_3 (valid_3),
    .valid_4 (valid_4), .valid_5 (valid_5), .valid_6 (valid_6), .valid_7 (valid_7),
    .din_0 (iqo_0), .din_1 (iqo_1), .din_2 (iqo_2), .din_3 (iqo_3),
    .din_4 (iqo_4), .din_5 (iqo_5), .din_6 (iqo_6), .din_7 (iqo_7),
    .coeff_flat0 (fir_coeff_flat0), .coeff_flat1 (fir_coeff_flat1),
    .active_sel (fir_active_sel), .coeff_frac (fir_coeff_frac),
    .dout_fir_0 (fir_0), .dout_fir_1 (fir_1), .dout_fir_2 (fir_2), .dout_fir_3 (fir_3),
    .dout_fir_4 (fir_4), .dout_fir_5 (fir_5), .dout_fir_6 (fir_6), .dout_fir_7 (fir_7),
    .sat_0 (fir_sat_0), .sat_1 (fir_sat_1), .sat_2 (fir_sat_2), .sat_3 (fir_sat_3),
    .sat_4 (fir_sat_4), .sat_5 (fir_sat_5), .sat_6 (fir_sat_6), .sat_7 (fir_sat_7));

  // ------------------------------------------------------------ PHASE
  phase_bank #(.DATA_WIDTH (16), .COEFF_WIDTH (COEFF_WIDTH), .COEFF_FRAC (16)) i_phase (
    .clk (clk), .rstn (1'b1), .valid_in (valid_0),
    .din_0 (fir_0), .din_1 (fir_1), .din_2 (fir_2), .din_3 (fir_3),
    .din_4 (fir_4), .din_5 (fir_5), .din_6 (fir_6), .din_7 (fir_7),
    .active_sel (phs_active_sel), .coeff_frac (phs_coeff_frac),
    .a_bank0 (phs_a_bank0), .b_bank0 (phs_b_bank0),
    .a_bank1 (phs_a_bank1), .b_bank1 (phs_b_bank1),
    .valid_out (),
    .dout_0 (dout_0), .dout_1 (dout_1), .dout_2 (dout_2), .dout_3 (dout_3),
    .dout_4 (dout_4), .dout_5 (dout_5), .dout_6 (dout_6), .dout_7 (dout_7),
    .sat_0 (phs_sat_0), .sat_1 (phs_sat_1), .sat_2 (phs_sat_2), .sat_3 (phs_sat_3),
    .sat_4 (phs_sat_4), .sat_5 (phs_sat_5), .sat_6 (phs_sat_6), .sat_7 (phs_sat_7));

endmodule
