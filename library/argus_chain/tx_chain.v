`timescale 1ns/1ps
// tx_chain -- RnP's TX chain on l_clk (ARGUS-120; RnP FPGA architecture,
// section 3): util_rfifo's 8 output lanes go through, in order,
//
//   tx_pattern_check   a passive tap (section 8), before IQO so that an IQO
//                      pattern never reads as a playback fault
//   iq_override        IQO: passthrough when idle, or DC / LFSR per lane
//   fir_bank           lane n advances on util_rfifo dout_valid_out_n (on
//                      every lane of a chip the same valid; xsim D.6 shows
//                      the DAC gets the same samples whichever chip's valid
//                      a FIR lane takes, at any chip B offset)
//   phase_bank         valid_in from dout_valid_out_0, valid_out unused: it
//                      runs free (tx-fir-phase.md section 2)
//
// and leave on dout_0..7 for axi_ad9361's dac_data_i0..q1 (lanes 0-3 chip A,
// 4-7 chip B) and the TX spectrum tap. Muting stays in axi_ad9361's DATA_SEL
// mux, after this chain (subset-playback.md section 4).
//
// Wiring only: no logic of its own. The modules are the RX chain's sources,
// unmodified (library/argus_crpa, plan D1), and the AXI controllers
// (axi_iq_ctrl, axi_fir_ctrl, axi_phase_ctrl) stay separate block-design
// cells: their buses come in here as they leave them, in s_axi_aclk; each
// module synchronizes what it needs into l_clk.
//
// Lane k = channel k/2, I for even k, Q for odd. FIR lanes 0 and 1 (CH0, the
// reference channel) are a fixed delay (chan_delay): their coefficients are
// ignored and fir_sat_0/1 stay 0.
//
// Fault variants, for the D.6 bench's negative controls only:
//   TX_CHAIN_FAULT_SWAP23      lanes 2 and 3 swapped at IQO's input
//   TX_CHAIN_FAULT_LANE_DELAY  lane 5 one strobe late at IQO's input
//   TX_CHAIN_FAULT_NO_PHS_SAT  phs_sat_0..7 tied to 0

module tx_chain #(
  parameter NUM_COEFF   = 21,
  parameter COEFF_WIDTH = 18
) (
  input  wire          clk,                       // l_clk

  // util_rfifo: dout_valid_out_n, dout_data_n; enable_n = the lane's
  // dac_enable from axi_ad9361 (DATA_SEL = DMA), util_rfifo's dout_enable_n
  input  wire          valid_0, valid_1, valid_2, valid_3,
  input  wire          valid_4, valid_5, valid_6, valid_7,
  input  wire          enable_0, enable_1, enable_2, enable_3,
  input  wire          enable_4, enable_5, enable_6, enable_7,
  input  wire [15:0]   data_0, data_1, data_2, data_3,
  input  wire [15:0]   data_4, data_5, data_6, data_7,

  // TX pattern checker, to and from argus_flags
  input  wire          chk_clear,
  input  wire [63:0]   chk_length,
  output wire [479:0]  chk_status,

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

  // to axi_ad9361 dac_data_*, and the TX spectrum tap
  output wire [15:0]   dout_0, dout_1, dout_2, dout_3,
  output wire [15:0]   dout_4, dout_5, dout_6, dout_7,

  // per-lane saturation, to argus_flags tx_fir_sat_n, tx_phs_sat_n
  output wire          fir_sat_0, fir_sat_1, fir_sat_2, fir_sat_3,
  output wire          fir_sat_4, fir_sat_5, fir_sat_6, fir_sat_7,
  output wire          phs_sat_0, phs_sat_1, phs_sat_2, phs_sat_3,
  output wire          phs_sat_4, phs_sat_5, phs_sat_6, phs_sat_7
);

  // ------------------------------------------------------------ checker
  tx_pattern_check i_check (
    .clk (clk), .clear (chk_clear), .length (chk_length),
    .valid_a (valid_0), .valid_b (valid_4),
    .enable ({enable_7, enable_6, enable_5, enable_4, enable_3, enable_2, enable_1, enable_0}),
    .data_0 (data_0), .data_1 (data_1), .data_2 (data_2), .data_3 (data_3),
    .data_4 (data_4), .data_5 (data_5), .data_6 (data_6), .data_7 (data_7),
    .status (chk_status));

  // ------------------------------------------------------------ IQO
  wire [15:0] in_2, in_3, in_5;
`ifdef TX_CHAIN_FAULT_SWAP23
  assign in_2 = data_3;
  assign in_3 = data_2;
`else
  assign in_2 = data_2;
  assign in_3 = data_3;
`endif
`ifdef TX_CHAIN_FAULT_LANE_DELAY
  reg [15:0] late_5 = 16'd0;
  always @(posedge clk) if (valid_5) late_5 <= data_5;
  assign in_5 = late_5;
`else
  assign in_5 = data_5;
`endif

  wire [15:0] iqo_0, iqo_1, iqo_2, iqo_3, iqo_4, iqo_5, iqo_6, iqo_7;

  iq_override #(.DATA_WIDTH (16), .NUM_LANES (8)) i_iqo (
    .clk (clk), .valid (valid_0),
    .din_0 (data_0), .din_1 (data_1), .din_2 (in_2), .din_3 (in_3),
    .din_4 (data_4), .din_5 (in_5), .din_6 (data_6), .din_7 (data_7),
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
  wire [7:0] ps;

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
    .sat_0 (ps[0]), .sat_1 (ps[1]), .sat_2 (ps[2]), .sat_3 (ps[3]),
    .sat_4 (ps[4]), .sat_5 (ps[5]), .sat_6 (ps[6]), .sat_7 (ps[7]));

`ifdef TX_CHAIN_FAULT_NO_PHS_SAT
  assign {phs_sat_7, phs_sat_6, phs_sat_5, phs_sat_4,
          phs_sat_3, phs_sat_2, phs_sat_1, phs_sat_0} = 8'd0;
`else
  assign {phs_sat_7, phs_sat_6, phs_sat_5, phs_sat_4,
          phs_sat_3, phs_sat_2, phs_sat_1, phs_sat_0} = ps;
`endif

endmodule
