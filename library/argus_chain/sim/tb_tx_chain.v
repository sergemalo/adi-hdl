// ARGUS-120, rungs D.6, D.7, D.8: tx_chain on the real TX path.
//
// As in fmcomms5_bd.tcl, plus the chain: a DMA model on util_upack2's
// s_axis (divclk), util_rfifo (din divclk, dout l_clk), tx_chain (l_clk),
// and two axi_ad9361_tx cores, chip A (ID 0, sync master) and chip B (ID 1),
// whose valids pace util_rfifo and whose DATA_SEL mux mutes after the chain.
// IQO, FIR and PHASE are driven by their real AXI controllers on a 100 MHz
// clock asynchronous to l_clk.
//
// Two things of axi_ad9361's top are modelled, not instanced (its LVDS
// interface needs the I/O primitives): the register on dac_valid_i0..q1
// (axi_ad9361.v:494-499, TDD off) and the interface's latch, which takes
// dac_data on dac_valid (xilinx/axi_ad9361_lvds_if.v:299-300): "the DAC
// input" below. dac_sync_enable (axi_ad9361.v:521, the RX ADC's valid) is
// held at 1: RX is idle here, and both cores take the same registered sync.
//
// Host steps, as ad9361_conv.c and cf_axi_dds do: RSTN = 3 (0x4040),
// RATECNTRL = 3 (0x404C, LVDS 2R2T, ad9361_conv.c:679), DATA_SEL per lane
// (0x4418 + 0x40*ch): DMA (2) or ZERO (3); then SYNC (0x4044) on chip A, whose
// dac_sync_out goes to chip B's dac_sync_in (fmcomms5_bd.tcl:114).
//
// +row=<n> picks the configuration (tcx_sim.py ROWS mirrors it):
//   0 idle        nothing written to the controllers: their reset (D.8)
//   1 ident       identity written into bank 1, banks flipped
//                 (+tapm1=1: lane 3's centre tap 65535 instead, a control)
//   2 iqo_dc      IQO on, DC, a different value per lane
//   3 fir_gain    FIR centre tap 1.5 on lanes 3 and 6
//   4 phs_gain    PHASE a = 1.5 on channel 2
//   5 rot         PHASE channel 1 rotated 90 degrees, channel 3 45 degrees
//   6 chipb_late  as idle, without the sync to chip B, whose reset is
//                 released +bdly=<n> AXI clocks later (default 37): its
//                 strobes leave chip A's edge; +bkick=<0..3> then sets chip
//                 B's rate counter once, for other offsets
//   7 mute_iqo    lanes 2, 3, 6, 7 on ZERO; IQO DC on every lane
//   8 mute_chain  lanes 0, 1, 4, 5 on ZERO; FIR 1.5 on lanes 2-7, PHASE
//                 45 degrees on every channel
//   9 mute_one    lanes 6, 7 on ZERO; IQO DC on every lane
//
// Bench fault (D.7's negative control): TB_FAULT_MUX_BEFORE, the mute moved
// before the chain: muted lanes are zeroed at the chain's input and every
// lane's DATA_SEL is DMA.
//
// rec.txt, for tcx_sim.py check (t: l_clk count, recorded at the negedge):
//   H row mute nosync tapm1 bkick
//   R c t r0..r3 f0..f3 p0..p3 fs ps   chip c's util_rfifo strobe (dout_valid_out
//                                      0 or 4): the chain's input lanes 4c..4c+3,
//                                      FIR's and PHASE's outputs, their sat bits
//   D c t d                            chip c's dac_valid: the 48-bit dac_data
//                                      the interface latches (lane k = bits 12k+11:12k)
//   U n                                divclk with util_upack2 underflowing while
//                                      recording (must be 0)
//   TB: ...                            a summary line

`timescale 1ns/100ps

module tb_tx_chain;

  localparam NC = 21, CW = 18, CENTER = (NC - 1) / 2;
  localparam NREC = 2000;                 // strobes recorded per chip

  integer row = 0, tapm1 = 0, bdly = 37, bkick = -1;
  reg     nosync = 1'b0;
  reg [7:0] mute = 8'd0;                  // lanes on ZERO

  // ------------------------------------------------------------ clocks
  reg l_clk = 1'b0;
  always #2 l_clk = ~l_clk;
  reg a_clk = 1'b0;
  always #5 a_clk = ~a_clk;

  wire div_raw;
  reg  divclk = 1'b0;
  util_clkdiv #(.SIM_DEVICE("ULTRASCALE"), .SEL_0_DIV(4), .SEL_1_DIV(2)) i_clkdiv (
    .clk (l_clk), .clk_sel (1'b0), .clk_out (div_raw));
  always @(div_raw) divclk <= div_raw;

  reg a_rstn = 1'b0;                      // AXI and up resets
  reg dout_rst = 1'b1;                    // util_rfifo dout side (l_clk)
  reg div_rstn = 1'b0;                    // divclk side
  initial begin
    #300; @(posedge a_clk) a_rstn <= 1'b1;
    @(posedge l_clk) dout_rst <= 1'b0;
    #40;  @(posedge divclk) div_rstn <= 1'b1;
  end

  // ------------------------------------------------------------ AXI-Lite: 0 IQO, 1 FIR, 2 PHASE
  reg  [2:0]  awvalid = 0, wvalid = 0;
  reg  [15:0] awaddr = 0;
  reg  [31:0] wdata = 0;
  wire [2:0]  awready, wready, bvalid;

  wire                 iqo_en, iqo_mode, iqo_hold;
  wire [127:0]         iqo_dc, iqo_seed;
  wire [8*NC*CW-1:0]   fc0, fc1;
  wire                 fsel;
  wire [4:0]           ffrac;
  wire [4*CW-1:0]      pa0, pb0, pa1, pb1;
  wire                 psel;
  wire [4:0]           pfrac;

  axi_iq_ctrl #(.NUM_LANES(8), .DATA_WIDTH(16)) i_iq_ctrl (
    .override_en(iqo_en), .pattern_mode(iqo_mode), .pattern_hold(iqo_hold),
    .dc_flat(iqo_dc), .seed_flat(iqo_seed),
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn),
    .s_axi_awvalid(awvalid[0]), .s_axi_awaddr(awaddr), .s_axi_awprot(3'd0), .s_axi_awready(awready[0]),
    .s_axi_wvalid(wvalid[0]), .s_axi_wdata(wdata), .s_axi_wstrb(4'hf), .s_axi_wready(wready[0]),
    .s_axi_bvalid(bvalid[0]), .s_axi_bresp(), .s_axi_bready(1'b1),
    .s_axi_arvalid(1'b0), .s_axi_araddr(16'd0), .s_axi_arprot(3'd0), .s_axi_arready(),
    .s_axi_rvalid(), .s_axi_rresp(), .s_axi_rdata(), .s_axi_rready(1'b1));

  axi_fir_ctrl #(.NUM_CHANNELS(8), .NUM_COEFF(NC), .COEFF_WIDTH(CW)) i_fir_ctrl (
    .coeff_flat0(fc0), .coeff_flat1(fc1), .active_sel(fsel), .coeff_frac(ffrac),
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn),
    .s_axi_awvalid(awvalid[1]), .s_axi_awaddr(awaddr), .s_axi_awprot(3'd0), .s_axi_awready(awready[1]),
    .s_axi_wvalid(wvalid[1]), .s_axi_wdata(wdata), .s_axi_wstrb(4'hf), .s_axi_wready(wready[1]),
    .s_axi_bvalid(bvalid[1]), .s_axi_bresp(), .s_axi_bready(1'b1),
    .s_axi_arvalid(1'b0), .s_axi_araddr(16'd0), .s_axi_arprot(3'd0), .s_axi_arready(),
    .s_axi_rvalid(), .s_axi_rresp(), .s_axi_rdata(), .s_axi_rready(1'b1));

  axi_phase_ctrl #(.COEFF_WIDTH(CW), .COEFF_FRAC(16)) i_phase_ctrl (
    .active_sel(psel), .coeff_frac_o(pfrac),
    .a_bank0(pa0), .b_bank0(pb0), .a_bank1(pa1), .b_bank1(pb1),
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn),
    .s_axi_awaddr(awaddr), .s_axi_awprot(3'd0), .s_axi_awvalid(awvalid[2]), .s_axi_awready(awready[2]),
    .s_axi_wdata(wdata), .s_axi_wstrb(4'hf), .s_axi_wvalid(wvalid[2]), .s_axi_wready(wready[2]),
    .s_axi_bresp(), .s_axi_bvalid(bvalid[2]), .s_axi_bready(1'b1),
    .s_axi_araddr(16'd0), .s_axi_arprot(3'd0), .s_axi_arvalid(1'b0), .s_axi_arready(),
    .s_axi_rdata(), .s_axi_rresp(), .s_axi_rvalid(), .s_axi_rready(1'b1));

  task wr(input integer b, input [15:0] a, input [31:0] d);
    begin
      @(posedge a_clk);
      awaddr <= a; wdata <= d; awvalid[b] <= 1'b1; wvalid[b] <= 1'b1;
      fork
        begin @(posedge a_clk); while (!awready[b]) @(posedge a_clk); awvalid[b] <= 1'b0; end
        begin @(posedge a_clk); while (!wready[b]) @(posedge a_clk); wvalid[b] <= 1'b0; end
      join
      while (!bvalid[b]) @(posedge a_clk);
    end
  endtask

  // ------------------------------------------------------------ axi_ad9361_tx x2, up bus
  reg  [1:0]  up_wreq = 2'd0;
  reg  [13:0] up_waddr = 14'd0;
  reg  [31:0] up_wdata = 32'd0;
  wire [1:0]  up_wack;

  task upw(input integer c, input [13:0] a, input [31:0] d);
    begin
      @(posedge a_clk);
      up_waddr <= a; up_wdata <= d; up_wreq[c] <= 1'b1;
      @(posedge a_clk); up_wreq[c] <= 1'b0;
      while (!up_wack[c]) @(posedge a_clk);
    end
  endtask

  wire [15:0] cdata [0:7];                // the chain's outputs
  wire [1:0]  dac_valid_c;
  wire [47:0] dac_data_c [0:1];
  wire [3:0]  dv_s [0:1];                 // dac_valid_i0, q0, i1, q1
  wire [3:0]  den_s [0:1];                // dac_enable_i0, q0, i1, q1
  wire [1:0]  sync_out;
  wire        dout_unf;

  genvar gc;
  generate for (gc = 0; gc < 2; gc = gc + 1) begin: g_core
    axi_ad9361_tx #(.ID(gc), .FPGA_TECHNOLOGY(3), .MODE_1R1T(0)) i_tx (
      .dac_clk (l_clk), .dac_valid (dac_valid_c[gc]), .dac_data (dac_data_c[gc]),
      .dac_clksel (), .dac_r1_mode (), .adc_data (48'd0),
      .up_dld (), .up_dwdata (), .up_drdata (80'd0), .delay_clk (a_clk), .delay_rst (),
      .delay_locked (1'b1),
      .dac_sync_enable (1'b1),
      .dac_sync_in ((gc == 0) ? sync_out[0] : (nosync ? 1'b0 : sync_out[0])),
      .dac_sync_out (sync_out[gc]),
      .dac_enable_i0 (den_s[gc][0]), .dac_valid_i0 (dv_s[gc][0]), .dac_data_i0 (cdata[4*gc + 0]),
      .dac_enable_q0 (den_s[gc][1]), .dac_valid_q0 (dv_s[gc][1]), .dac_data_q0 (cdata[4*gc + 1]),
      .dac_enable_i1 (den_s[gc][2]), .dac_valid_i1 (dv_s[gc][2]), .dac_data_i1 (cdata[4*gc + 2]),
      .dac_enable_q1 (den_s[gc][3]), .dac_valid_q1 (dv_s[gc][3]), .dac_data_q1 (cdata[4*gc + 3]),
      .dac_dunf (dout_unf),
      .up_dac_gpio_in (32'd0), .up_dac_gpio_out (),
      .up_pps_rcounter (32'd0), .up_pps_status (1'b0), .up_pps_irq_mask (),
      .up_rstn (a_rstn), .up_clk (a_clk),
      .up_wreq (up_wreq[gc]), .up_waddr (up_waddr), .up_wdata (up_wdata), .up_wack (up_wack[gc]),
      .up_rreq (1'b0), .up_raddr (14'd0), .up_rdata (), .up_rack ());
  end endgenerate

  // axi_ad9361.v:494-499: one more register on the valids, TDD off
  reg  [7:0] dac_valid_l = 8'd0;
  always @(posedge l_clk) dac_valid_l <= {dv_s[1], dv_s[0]};
  wire [7:0] dac_en = {den_s[1], den_s[0]};

  // ------------------------------------------------------------ DMA model
  reg          dma_on = 1'b0;
  wire         s_axis_ready;
  reg  [127:0] s_axis_data = 128'd0;
  wire         s_axis_valid = div_rstn && dma_on;
  integer      rs = 120, n_beats = 0, n_unf = 0, wi;
  reg          rec_on = 1'b0;

  function [15:0] word(input integer dummy);
    reg [2:0] pick;
    begin
      pick = $random(rs);
      if (pick == 0) begin
        case ({$random(rs)} % 4)
          0: word = 16'h8000;  1: word = 16'h8001;
          2: word = 16'h7fff;  default: word = 16'h7ff0;
        endcase
      end else word = $random(rs);
    end
  endfunction

  task next_beat;
    begin for (wi = 0; wi < 8; wi = wi + 1) s_axis_data[16 * wi +: 16] = word(0); end
  endtask

  initial next_beat;
  always @(posedge divclk)
    if (s_axis_valid && s_axis_ready) begin n_beats <= n_beats + 1; next_beat; end

  // ------------------------------------------------------------ upack2, rfifo
  wire [7:0]  up_enable;
  wire        fifo_rd_en, fifo_rd_valid, fifo_rd_underflow;
  wire [15:0] fifo_rd_data [0:7];
  wire [15:0] dout_data [0:7];
  wire [7:0]  dout_valid_out;

  always @(posedge divclk) if (rec_on && fifo_rd_underflow) n_unf <= n_unf + 1;

  util_upack2 #(.NUM_OF_CHANNELS (8), .SAMPLE_DATA_WIDTH (16)) i_upack (
    .clk (divclk), .reset (~div_rstn),
    .enable_0 (up_enable[0]), .enable_1 (up_enable[1]), .enable_2 (up_enable[2]), .enable_3 (up_enable[3]),
    .enable_4 (up_enable[4]), .enable_5 (up_enable[5]), .enable_6 (up_enable[6]), .enable_7 (up_enable[7]),
    .fifo_rd_en (fifo_rd_en), .fifo_rd_valid (fifo_rd_valid), .fifo_rd_underflow (fifo_rd_underflow),
    .fifo_rd_data_0 (fifo_rd_data[0]), .fifo_rd_data_1 (fifo_rd_data[1]),
    .fifo_rd_data_2 (fifo_rd_data[2]), .fifo_rd_data_3 (fifo_rd_data[3]),
    .fifo_rd_data_4 (fifo_rd_data[4]), .fifo_rd_data_5 (fifo_rd_data[5]),
    .fifo_rd_data_6 (fifo_rd_data[6]), .fifo_rd_data_7 (fifo_rd_data[7]),
    .s_axis_valid (s_axis_valid), .s_axis_ready (s_axis_ready), .s_axis_data (s_axis_data));

  util_rfifo #(.NUM_OF_CHANNELS (8), .DIN_DATA_WIDTH (16), .DOUT_DATA_WIDTH (16),
               .DIN_ADDRESS_WIDTH (4)) i_rfifo (
    .din_rstn (div_rstn), .din_clk (divclk),
    .din_enable_0 (up_enable[0]), .din_valid_0 (fifo_rd_en), .din_valid_in_0 (fifo_rd_valid), .din_data_0 (fifo_rd_data[0]),
    .din_enable_1 (up_enable[1]), .din_valid_1 (),           .din_valid_in_1 (fifo_rd_valid), .din_data_1 (fifo_rd_data[1]),
    .din_enable_2 (up_enable[2]), .din_valid_2 (),           .din_valid_in_2 (fifo_rd_valid), .din_data_2 (fifo_rd_data[2]),
    .din_enable_3 (up_enable[3]), .din_valid_3 (),           .din_valid_in_3 (fifo_rd_valid), .din_data_3 (fifo_rd_data[3]),
    .din_enable_4 (up_enable[4]), .din_valid_4 (),           .din_valid_in_4 (fifo_rd_valid), .din_data_4 (fifo_rd_data[4]),
    .din_enable_5 (up_enable[5]), .din_valid_5 (),           .din_valid_in_5 (fifo_rd_valid), .din_data_5 (fifo_rd_data[5]),
    .din_enable_6 (up_enable[6]), .din_valid_6 (),           .din_valid_in_6 (fifo_rd_valid), .din_data_6 (fifo_rd_data[6]),
    .din_enable_7 (up_enable[7]), .din_valid_7 (),           .din_valid_in_7 (fifo_rd_valid), .din_data_7 (fifo_rd_data[7]),
    .din_unf (fifo_rd_underflow),
    .dout_rst (dout_rst), .dout_clk (l_clk),
    .dout_enable_0 (dac_en[0]), .dout_valid_0 (dac_valid_l[0]), .dout_valid_out_0 (dout_valid_out[0]), .dout_data_0 (dout_data[0]),
    .dout_enable_1 (dac_en[1]), .dout_valid_1 (dac_valid_l[1]), .dout_valid_out_1 (dout_valid_out[1]), .dout_data_1 (dout_data[1]),
    .dout_enable_2 (dac_en[2]), .dout_valid_2 (dac_valid_l[2]), .dout_valid_out_2 (dout_valid_out[2]), .dout_data_2 (dout_data[2]),
    .dout_enable_3 (dac_en[3]), .dout_valid_3 (dac_valid_l[3]), .dout_valid_out_3 (dout_valid_out[3]), .dout_data_3 (dout_data[3]),
    .dout_enable_4 (dac_en[4]), .dout_valid_4 (dac_valid_l[4]), .dout_valid_out_4 (dout_valid_out[4]), .dout_data_4 (dout_data[4]),
    .dout_enable_5 (dac_en[5]), .dout_valid_5 (dac_valid_l[5]), .dout_valid_out_5 (dout_valid_out[5]), .dout_data_5 (dout_data[5]),
    .dout_enable_6 (dac_en[6]), .dout_valid_6 (dac_valid_l[6]), .dout_valid_out_6 (dout_valid_out[6]), .dout_data_6 (dout_data[6]),
    .dout_enable_7 (dac_en[7]), .dout_valid_7 (dac_valid_l[7]), .dout_valid_out_7 (dout_valid_out[7]), .dout_data_7 (dout_data[7]),
    .dout_unf (dout_unf));

  // ------------------------------------------------------------ the chain
  wire [15:0] cin [0:7];
  genvar gl;
  generate for (gl = 0; gl < 8; gl = gl + 1) begin: g_in
`ifdef TB_FAULT_MUX_BEFORE
    assign cin[gl] = mute[gl] ? 16'd0 : dout_data[gl];
`else
    assign cin[gl] = dout_data[gl];
`endif
  end endgenerate

  wire [7:0] fsat, psat;

  tx_chain #(.NUM_COEFF (NC), .COEFF_WIDTH (CW)) dut (
    .clk (l_clk),
    .valid_0 (dout_valid_out[0]), .valid_1 (dout_valid_out[1]), .valid_2 (dout_valid_out[2]), .valid_3 (dout_valid_out[3]),
    .valid_4 (dout_valid_out[4]), .valid_5 (dout_valid_out[5]), .valid_6 (dout_valid_out[6]), .valid_7 (dout_valid_out[7]),
    .enable_0 (dac_en[0]), .enable_1 (dac_en[1]), .enable_2 (dac_en[2]), .enable_3 (dac_en[3]),
    .enable_4 (dac_en[4]), .enable_5 (dac_en[5]), .enable_6 (dac_en[6]), .enable_7 (dac_en[7]),
    .data_0 (cin[0]), .data_1 (cin[1]), .data_2 (cin[2]), .data_3 (cin[3]),
    .data_4 (cin[4]), .data_5 (cin[5]), .data_6 (cin[6]), .data_7 (cin[7]),
    .chk_clear (1'b0), .chk_length (64'd0), .chk_status (),
    .iqo_override_en (iqo_en), .iqo_pattern_mode (iqo_mode), .iqo_pattern_hold (iqo_hold),
    .iqo_dc_flat (iqo_dc), .iqo_seed_flat (iqo_seed),
    .fir_coeff_flat0 (fc0), .fir_coeff_flat1 (fc1), .fir_active_sel (fsel), .fir_coeff_frac (ffrac),
    .phs_active_sel (psel), .phs_coeff_frac (pfrac),
    .phs_a_bank0 (pa0), .phs_b_bank0 (pb0), .phs_a_bank1 (pa1), .phs_b_bank1 (pb1),
    .dout_0 (cdata[0]), .dout_1 (cdata[1]), .dout_2 (cdata[2]), .dout_3 (cdata[3]),
    .dout_4 (cdata[4]), .dout_5 (cdata[5]), .dout_6 (cdata[6]), .dout_7 (cdata[7]),
    .fir_sat_0 (fsat[0]), .fir_sat_1 (fsat[1]), .fir_sat_2 (fsat[2]), .fir_sat_3 (fsat[3]),
    .fir_sat_4 (fsat[4]), .fir_sat_5 (fsat[5]), .fir_sat_6 (fsat[6]), .fir_sat_7 (fsat[7]),
    .phs_sat_0 (psat[0]), .phs_sat_1 (psat[1]), .phs_sat_2 (psat[2]), .phs_sat_3 (psat[3]),
    .phs_sat_4 (psat[4]), .phs_sat_5 (psat[5]), .phs_sat_6 (psat[6]), .phs_sat_7 (psat[7]));

  // FIR's outputs, read inside the wrapper
  wire [15:0] fout [0:7];
  assign fout[0] = dut.fir_0; assign fout[1] = dut.fir_1; assign fout[2] = dut.fir_2;
  assign fout[3] = dut.fir_3; assign fout[4] = dut.fir_4; assign fout[5] = dut.fir_5;
  assign fout[6] = dut.fir_6; assign fout[7] = dut.fir_7;

  // ------------------------------------------------------------ record
  integer f, tk = 0, n_r [0:1], n_d [0:1], c, k;
  initial begin n_r[0] = 0; n_r[1] = 0; n_d[0] = 0; n_d[1] = 0; end
  always @(posedge l_clk) tk <= tk + 1;

  always @(negedge l_clk) if (rec_on) begin
    for (c = 0; c < 2; c = c + 1) begin
      if (dout_valid_out[4 * c]) begin
        $fwrite(f, "R %0d %0d", c, tk);
        for (k = 0; k < 4; k = k + 1) $fwrite(f, " %h", cin[4 * c + k]);
        for (k = 0; k < 4; k = k + 1) $fwrite(f, " %h", fout[4 * c + k]);
        for (k = 0; k < 4; k = k + 1) $fwrite(f, " %h", cdata[4 * c + k]);
        $fwrite(f, " %h %h\n", fsat[4 * c +: 4], psat[4 * c +: 4]);
        n_r[c] = n_r[c] + 1;
      end
      if (dac_valid_c[c]) begin
        $fwrite(f, "D %0d %0d %h\n", c, tk, dac_data_c[c]);
        n_d[c] = n_d[c] + 1;
      end
    end
  end

  // ------------------------------------------------------------ host
  reg [CW-1:0] tap [0:7];                 // centre tap per FIR lane (others 0)
  reg [CW-1:0] pa [0:3], pb [0:3];
  reg [15:0]   dc [0:7];
  reg          iqo_on;
  integer      ch, j;

  task fir_load;   // every tap of lanes 2..7 into bank 1, then flip
    begin
      for (ch = 2; ch < 8; ch = ch + 1) for (j = 0; j < NC; j = j + 1)
        wr(1, 16'h8000 + ch * 16'h100 + 16'h80 + 4 * j,
           (j == CENTER) ? {{14{tap[ch][CW-1]}}, tap[ch]} : 32'd0);
      wr(1, 16'h000c, 32'd1);
    end
  endtask

  task phase_load; // a, b of every channel into bank 1, then flip
    begin
      for (ch = 0; ch < 4; ch = ch + 1) begin
        wr(2, 16'h8000 + ch * 16'h100 + 16'h80,     {{14{pa[ch][CW-1]}}, pa[ch]});
        wr(2, 16'h8000 + ch * 16'h100 + 16'h80 + 4, {{14{pb[ch][CW-1]}}, pb[ch]});
      end
      wr(2, 16'h000c, 32'd1);
    end
  endtask

  task iqo_load;
    begin
      for (ch = 0; ch < 8; ch = ch + 1) wr(0, 16'h0040 + 4 * ch, {16'd0, dc[ch]});
      wr(0, 16'h0008, 32'd1);             // override on, DC
    end
  endtask

  task data_sel(input integer cc);
    begin
      for (ch = 0; ch < 4; ch = ch + 1)
`ifdef TB_FAULT_MUX_BEFORE
        upw(cc, 14'h1106 + 14'h10 * ch, 32'd2);
`else
        upw(cc, 14'h1106 + 14'h10 * ch, mute[4 * cc + ch] ? 32'd3 : 32'd2);
`endif
    end
  endtask

  initial begin
    if (!$value$plusargs("row=%d", row)) row = 0;
    if (!$value$plusargs("tapm1=%d", tapm1)) tapm1 = 0;
    if (!$value$plusargs("bdly=%d", bdly)) bdly = 37;
    if (!$value$plusargs("bkick=%d", bkick)) bkick = -1;
    case (row)
      7: mute = 8'b1100_1100;
      8: mute = 8'b0011_0011;
      9: mute = 8'b1100_0000;
      default: mute = 8'd0;
    endcase
    nosync = (row == 6);
    for (ch = 0; ch < 8; ch = ch + 1) tap[ch] = 18'd65536;
    for (ch = 0; ch < 4; ch = ch + 1) begin pa[ch] = 18'd65536; pb[ch] = 18'd0; end
    dc[0] = 16'h7fff; dc[1] = 16'h8000; dc[2] = 16'h1234; dc[3] = 16'hedcb;
    dc[4] = 16'h7ff0; dc[5] = 16'h800f; dc[6] = 16'h0010; dc[7] = 16'hfff0;

    f = $fopen("rec.txt", "w");
    $fwrite(f, "H %0d %h %0d %0d %0d\n", row, mute, nosync, tapm1, bkick);
    wait (a_rstn);
    repeat (10) @(posedge a_clk);

    // cores: reset, rate, DATA_SEL, sync
    upw(0, 14'h1010, 32'd3);
    if (!nosync) upw(1, 14'h1010, 32'd3);
    upw(0, 14'h1013, 32'd3);
    upw(1, 14'h1013, 32'd3);
    data_sel(0);
    data_sel(1);
    upw(0, 14'h1011, 32'd1);
    if (nosync) begin
      repeat (bdly) @(posedge a_clk);
      upw(1, 14'h1010, 32'd3);
    end

    // controllers
    case (row)
      1: begin
           if (tapm1) tap[3] = 18'd65535;
           fir_load; phase_load;
         end
      2, 7, 9: iqo_load;
      3: begin tap[3] = 18'd98304; tap[6] = 18'd98304; fir_load; end
      4: begin pa[2] = 18'd98304; phase_load; end
      5: begin
           pa[1] = 18'd0;     pb[1] = 18'd65536;
           pa[3] = 18'd46341; pb[3] = 18'd46341;
           phase_load;
         end
      8: begin
           for (ch = 2; ch < 8; ch = ch + 1) tap[ch] = 18'd98304;
           for (ch = 0; ch < 4; ch = ch + 1) begin pa[ch] = 18'd46341; pb[ch] = 18'd46341; end
           fir_load; phase_load;
         end
      default: ;
    endcase
    repeat (20) @(posedge a_clk);

    if (nosync && bkick >= 0) begin
      // set chip B's rate counter once, on chip A's count 0: any phase a
      // missing sync can leave
      wait (g_core[1].i_tx.dac_rst == 1'b0);
      repeat (8) @(posedge l_clk);
      @(posedge l_clk); while (g_core[0].i_tx.dac_rate_cnt != 16'd0) @(posedge l_clk);
      #0.1 force g_core[1].i_tx.dac_rate_cnt = bkick;
      @(posedge l_clk); #0.1 release g_core[1].i_tx.dac_rate_cnt;
    end

    // stream; record once the chain is full of streamed samples
    @(posedge divclk) dma_on <= 1'b1;
    repeat (400) @(posedge dout_valid_out[0]);
    @(posedge l_clk) rec_on <= 1'b1;
    wait (n_r[0] >= NREC && n_r[1] >= NREC);
    @(posedge l_clk) rec_on <= 1'b0;
    @(negedge l_clk);
    $fwrite(f, "U %0d\n", n_unf);
    $fclose(f);
    $display("TB: row %0d mute %h nosync %0d tapm1 %0d: %0d beats, strobes %0d/%0d, dac %0d/%0d, %0d underflow cycles while recording",
             row, mute, nosync, tapm1, n_beats, n_r[0], n_r[1], n_d[0], n_d[1], n_unf);
    $finish;
  end

  initial begin
    #2_000_000;
    $display("TB: TIMEOUT");
    $finish;
  end

endmodule
