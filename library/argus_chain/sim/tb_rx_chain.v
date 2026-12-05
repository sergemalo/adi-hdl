// ARGUS-121, rung D.8 (RX): rx_chain on the real RX path, out of reset.
//
// As in fmcomms5_bd.tcl, with the chain between util_wfifo and util_cpack2:
// an ADC model (both cores: 12-bit samples sign-extended to 16 bits, as
// ad9361_conv.c sets SIGNEXT; one valid every 4 l_clk, 2R2T), util_wfifo
// (din l_clk, dout divclk), rx_chain (divclk), util_cpack2 (divclk:
// fifo_wr_en from util_wfifo dout_valid_0, enables from util_wfifo, data from
// the chain). IQO, FIR and PHASE take their real AXI controllers' outputs, on
// a 100 MHz clock asynchronous to divclk; nothing is ever written to them:
// this is the idle state of Arch section 10 item 4.
//
// +row=<n> picks the ADC enables (rxc_sim.py ROWS mirrors it):
//   0 idle      all 8 lanes
//   1 ch0_only  lanes 0, 1 (a recording of CH0 alone, ARGUS-89)
//   2 ch13      lanes 2, 3, 6, 7
//   3 ch012     lanes 0-5
//
// Bench faults (negative controls):
//   TB_FAULT_PACK_BEFORE  util_cpack2 fed from util_wfifo, the chain bypassed
//                         (the block design before ARGUS-121)
//   TB_FAULT_CLIP_CLEAR   the chain's clip_clear held at 1
//
// rec.txt, for rxc_sim.py check:
//   H row enables
//   R i0..i7 o0..o7 fs ps   each util_wfifo dout_valid_0 beat from reset: the
//                           chain's input and output lanes, FIR's and PHASE's
//                           sat bits (recorded at the negedge)
//   P w                     each util_cpack2 packed_fifo_wr_en: the 128-bit word
//   C flags c0..c7          clip flags and counts after the last R beat
//   TB: ...                 a summary line

`timescale 1ns/100ps

module tb_rx_chain;

  localparam NC = 21, CW = 18;
  localparam NREC = 3000;                 // beats recorded

  integer row = 0;
  reg [7:0] en = 8'hff;

  // ------------------------------------------------------------ clocks, resets
  reg l_clk = 1'b0;
  always #2 l_clk = ~l_clk;
  reg a_clk = 1'b0;
  always #5 a_clk = ~a_clk;

  wire div_raw;
  reg  divclk = 1'b0;
  util_clkdiv #(.SIM_DEVICE("ULTRASCALE"), .SEL_0_DIV(4), .SEL_1_DIV(2)) i_clkdiv (
    .clk (l_clk), .clk_sel (1'b0), .clk_out (div_raw));
  always @(div_raw) divclk <= div_raw;

  reg a_rstn = 1'b0;                      // AXI reset
  reg din_rst = 1'b1;                     // axi_ad9361 rst (l_clk)
  reg div_rstn = 1'b0;                    // proc_sys_reset on divclk
  initial begin
    #300; @(posedge a_clk) a_rstn <= 1'b1;
    @(posedge l_clk) din_rst <= 1'b0;
    #40;  @(posedge divclk) div_rstn <= 1'b1;
  end

  // ------------------------------------------------------------ controllers, never written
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
    .s_axi_awvalid(1'b0), .s_axi_awaddr(16'd0), .s_axi_awprot(3'd0), .s_axi_awready(),
    .s_axi_wvalid(1'b0), .s_axi_wdata(32'd0), .s_axi_wstrb(4'hf), .s_axi_wready(),
    .s_axi_bvalid(), .s_axi_bresp(), .s_axi_bready(1'b1),
    .s_axi_arvalid(1'b0), .s_axi_araddr(16'd0), .s_axi_arprot(3'd0), .s_axi_arready(),
    .s_axi_rvalid(), .s_axi_rresp(), .s_axi_rdata(), .s_axi_rready(1'b1));

  axi_fir_ctrl #(.NUM_CHANNELS(8), .NUM_COEFF(NC), .COEFF_WIDTH(CW)) i_fir_ctrl (
    .coeff_flat0(fc0), .coeff_flat1(fc1), .active_sel(fsel), .coeff_frac(ffrac),
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn),
    .s_axi_awvalid(1'b0), .s_axi_awaddr(16'd0), .s_axi_awprot(3'd0), .s_axi_awready(),
    .s_axi_wvalid(1'b0), .s_axi_wdata(32'd0), .s_axi_wstrb(4'hf), .s_axi_wready(),
    .s_axi_bvalid(), .s_axi_bresp(), .s_axi_bready(1'b1),
    .s_axi_arvalid(1'b0), .s_axi_araddr(16'd0), .s_axi_arprot(3'd0), .s_axi_arready(),
    .s_axi_rvalid(), .s_axi_rresp(), .s_axi_rdata(), .s_axi_rready(1'b1));

  axi_phase_ctrl #(.COEFF_WIDTH(CW), .COEFF_FRAC(16)) i_phase_ctrl (
    .active_sel(psel), .coeff_frac_o(pfrac),
    .a_bank0(pa0), .b_bank0(pb0), .a_bank1(pa1), .b_bank1(pb1),
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn),
    .s_axi_awaddr(16'd0), .s_axi_awprot(3'd0), .s_axi_awvalid(1'b0), .s_axi_awready(),
    .s_axi_wdata(32'd0), .s_axi_wstrb(4'hf), .s_axi_wvalid(1'b0), .s_axi_wready(),
    .s_axi_bresp(), .s_axi_bvalid(), .s_axi_bready(1'b1),
    .s_axi_araddr(16'd0), .s_axi_arprot(3'd0), .s_axi_arvalid(1'b0), .s_axi_arready(),
    .s_axi_rdata(), .s_axi_rresp(), .s_axi_rvalid(), .s_axi_rready(1'b1));

  // ------------------------------------------------------------ ADC model (both cores)
  integer     rs = 77, ai;
  reg [1:0]   acnt = 2'd0;
  reg         adc_valid = 1'b0;
  reg [15:0]  adc [0:7];

  function [15:0] sample(input integer dummy);
    reg [2:0]  pick;
    reg [11:0] s;
    begin
      pick = $random(rs);
      if (pick == 0) begin
        case ({$random(rs)} % 4)
          0: s = 12'h7ff;  1: s = 12'h800;     // the rails: clipped
          2: s = 12'h7fe;  default: s = 12'h801;
        endcase
      end else s = $random(rs);
      sample = {{4{s[11]}}, s};
    end
  endfunction

  initial for (ai = 0; ai < 8; ai = ai + 1) adc[ai] = 16'd0;
  always @(posedge l_clk) begin
    if (din_rst) begin acnt <= 2'd0; adc_valid <= 1'b0; end
    else begin
      acnt <= acnt + 2'd1;
      adc_valid <= (acnt == 2'd0);
      if (acnt == 2'd0) for (ai = 0; ai < 8; ai = ai + 1) adc[ai] <= sample(0);
    end
  end

  // ------------------------------------------------------------ util_wfifo
  wire [15:0] wd [0:7];
  wire [7:0]  wv, we;
  wire        pack_ovf;

  util_wfifo #(.NUM_OF_CHANNELS (8), .DIN_DATA_WIDTH (16), .DOUT_DATA_WIDTH (16),
               .DIN_ADDRESS_WIDTH (4)) i_wfifo (
    .din_rst (din_rst), .din_clk (l_clk),
    .din_enable_0 (en[0]), .din_valid_0 (adc_valid), .din_data_0 (adc[0]),
    .din_enable_1 (en[1]), .din_valid_1 (adc_valid), .din_data_1 (adc[1]),
    .din_enable_2 (en[2]), .din_valid_2 (adc_valid), .din_data_2 (adc[2]),
    .din_enable_3 (en[3]), .din_valid_3 (adc_valid), .din_data_3 (adc[3]),
    .din_enable_4 (en[4]), .din_valid_4 (adc_valid), .din_data_4 (adc[4]),
    .din_enable_5 (en[5]), .din_valid_5 (adc_valid), .din_data_5 (adc[5]),
    .din_enable_6 (en[6]), .din_valid_6 (adc_valid), .din_data_6 (adc[6]),
    .din_enable_7 (en[7]), .din_valid_7 (adc_valid), .din_data_7 (adc[7]),
    .din_ovf (),
    .dout_rstn (div_rstn), .dout_clk (divclk),
    .dout_enable_0 (we[0]), .dout_valid_0 (wv[0]), .dout_data_0 (wd[0]),
    .dout_enable_1 (we[1]), .dout_valid_1 (wv[1]), .dout_data_1 (wd[1]),
    .dout_enable_2 (we[2]), .dout_valid_2 (wv[2]), .dout_data_2 (wd[2]),
    .dout_enable_3 (we[3]), .dout_valid_3 (wv[3]), .dout_data_3 (wd[3]),
    .dout_enable_4 (we[4]), .dout_valid_4 (wv[4]), .dout_data_4 (wd[4]),
    .dout_enable_5 (we[5]), .dout_valid_5 (wv[5]), .dout_data_5 (wd[5]),
    .dout_enable_6 (we[6]), .dout_valid_6 (wv[6]), .dout_data_6 (wd[6]),
    .dout_enable_7 (we[7]), .dout_valid_7 (wv[7]), .dout_data_7 (wd[7]),
    .dout_ovf (pack_ovf));

  // ------------------------------------------------------------ the chain
  wire [15:0]  cd [0:7];
  wire [7:0]   fsat, psat, clip_flag;
  wire [255:0] clip_count;
`ifdef TB_FAULT_CLIP_CLEAR
  wire clip_clear = 1'b1;
`else
  wire clip_clear = 1'b0;
`endif

  rx_chain #(.NUM_COEFF (NC), .COEFF_WIDTH (CW)) dut (
    .clk (divclk),
    .valid_0 (wv[0]), .valid_1 (wv[1]), .valid_2 (wv[2]), .valid_3 (wv[3]),
    .valid_4 (wv[4]), .valid_5 (wv[5]), .valid_6 (wv[6]), .valid_7 (wv[7]),
    .data_0 (wd[0]), .data_1 (wd[1]), .data_2 (wd[2]), .data_3 (wd[3]),
    .data_4 (wd[4]), .data_5 (wd[5]), .data_6 (wd[6]), .data_7 (wd[7]),
    .clip_clear (clip_clear), .clip_flag (clip_flag), .clip_count_flat (clip_count),
    .iqo_override_en (iqo_en), .iqo_pattern_mode (iqo_mode), .iqo_pattern_hold (iqo_hold),
    .iqo_dc_flat (iqo_dc), .iqo_seed_flat (iqo_seed),
    .fir_coeff_flat0 (fc0), .fir_coeff_flat1 (fc1), .fir_active_sel (fsel), .fir_coeff_frac (ffrac),
    .phs_active_sel (psel), .phs_coeff_frac (pfrac),
    .phs_a_bank0 (pa0), .phs_b_bank0 (pb0), .phs_a_bank1 (pa1), .phs_b_bank1 (pb1),
    .dout_0 (cd[0]), .dout_1 (cd[1]), .dout_2 (cd[2]), .dout_3 (cd[3]),
    .dout_4 (cd[4]), .dout_5 (cd[5]), .dout_6 (cd[6]), .dout_7 (cd[7]),
    .fir_sat_0 (fsat[0]), .fir_sat_1 (fsat[1]), .fir_sat_2 (fsat[2]), .fir_sat_3 (fsat[3]),
    .fir_sat_4 (fsat[4]), .fir_sat_5 (fsat[5]), .fir_sat_6 (fsat[6]), .fir_sat_7 (fsat[7]),
    .phs_sat_0 (psat[0]), .phs_sat_1 (psat[1]), .phs_sat_2 (psat[2]), .phs_sat_3 (psat[3]),
    .phs_sat_4 (psat[4]), .phs_sat_5 (psat[5]), .phs_sat_6 (psat[6]), .phs_sat_7 (psat[7]));

  // ------------------------------------------------------------ util_cpack2
  wire [15:0]  pin [0:7];
  genvar gl;
  generate for (gl = 0; gl < 8; gl = gl + 1) begin: g_pin
`ifdef TB_FAULT_PACK_BEFORE
    assign pin[gl] = wd[gl];
`else
    assign pin[gl] = cd[gl];
`endif
  end endgenerate

  wire         pk_wr;
  wire [127:0] pk_data;

  util_cpack2 #(.NUM_OF_CHANNELS (8), .SAMPLE_DATA_WIDTH (16)) i_pack (
    .clk (divclk), .reset (~div_rstn),
    .enable_0 (we[0]), .enable_1 (we[1]), .enable_2 (we[2]), .enable_3 (we[3]),
    .enable_4 (we[4]), .enable_5 (we[5]), .enable_6 (we[6]), .enable_7 (we[7]),
    .fifo_wr_en (wv[0]), .fifo_wr_overflow (pack_ovf),
    .fifo_wr_data_0 (pin[0]), .fifo_wr_data_1 (pin[1]), .fifo_wr_data_2 (pin[2]),
    .fifo_wr_data_3 (pin[3]), .fifo_wr_data_4 (pin[4]), .fifo_wr_data_5 (pin[5]),
    .fifo_wr_data_6 (pin[6]), .fifo_wr_data_7 (pin[7]),
    .packed_fifo_wr_en (pk_wr), .packed_fifo_wr_overflow (1'b0),
    .packed_fifo_wr_data (pk_data), .packed_sync ());

  // ------------------------------------------------------------ record
  integer f, n_r = 0, n_p = 0, k;
  reg     rec_on = 1'b0;

  always @(negedge divclk) if (rec_on) begin
    if (wv[0]) begin
      $fwrite(f, "R");
      for (k = 0; k < 8; k = k + 1) $fwrite(f, " %h", wd[k]);
      for (k = 0; k < 8; k = k + 1) $fwrite(f, " %h", cd[k]);
      $fwrite(f, " %h %h\n", fsat, psat);
      n_r = n_r + 1;
    end
    if (pk_wr) begin
      $fwrite(f, "P %h\n", pk_data);
      n_p = n_p + 1;
    end
  end

  initial begin
    if (!$value$plusargs("row=%d", row)) row = 0;
    case (row)
      1: en = 8'b0000_0011;
      2: en = 8'b1100_1100;
      3: en = 8'b0011_1111;
      default: en = 8'hff;
    endcase
    f = $fopen("rec.txt", "w");
    $fwrite(f, "H %0d %h\n", row, en);
    // from the first beat util_wfifo gives: every beat the chain and the
    // clip counters ever see
    wait (div_rstn);
    @(negedge divclk) rec_on = 1'b1;
    wait (n_r >= NREC);                   // on the negedge of the last beat
    rec_on = 1'b0;
    // the last recorded beat is counted on the next posedge, the beat after
    // it one divclk later
    @(posedge divclk); #1;
    $fwrite(f, "C %h", clip_flag);
    for (k = 0; k < 8; k = k + 1) $fwrite(f, " %0d", clip_count[32 * k +: 32]);
    $fwrite(f, "\n");
    $fclose(f);
    $display("TB: row %0d enables %h: %0d beats, %0d packed words", row, en, n_r, n_p);
    $finish;
  end

  initial begin
    #2_000_000;
    $display("TB: TIMEOUT");
    $finish;
  end

endmodule
