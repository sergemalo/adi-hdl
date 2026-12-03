`timescale 1ns/1ps
// ARGUS-117, rung D.3: CRPA's FIR and PHASE as RnP's RX chain uses them
// (fir_bank -> phase_bank on divclk, valid continuous as util_wfifo's at 2R2T),
// with their controllers on AXI. Beside them, CRPA's unmodified fir_bank and
// phase_bank (renamed crpa_*, from the byte-identical copy) take the same
// samples and the same coefficient buses.
//
// The bench only drives and records; fp_sim.py checks everything against its
// own model. Recorded at every falling edge (valid is 1 on every clock):
//   B phase x0..x7 f0..f7 fsat p0..p7 psat cf0..cf7 cp0..cp7       (hex)
//     x  = input, f = fir_bank output, p = phase_bank output,
//     fsat, psat = the 8 saturation bits (lane k = bit k),
//     cf, cp = CRPA's fir_bank and phase_bank outputs
// The coefficients each phase is meant to run, as the host means them:
//   F phase lane tap0..tap20   (lanes 2..7)      P phase ch a b
// Register reads: R block addr value (block 0 = FIR, 1 = PHASE).
//
// Phases (0 while the host writes the inactive bank and flips CTRL):
//   1 after reset, nothing written: both controllers at their reset values
//   2 random FIR taps on lanes 2..7, random PHASE a, b (|a|, |b| <= 0.75)
//   3 gain above 1: FIR lanes 2, 3 centre tap 1.5; PHASE ch0 a = -1,
//     ch2 a = 1.5, ch3 a = b = 1 (|g| = 1.41); the rest identity
//   4 identity written by the host, both blocks
// Input: random full-scale 16-bit samples, with -32768, -32767, +32767 and 0
// injected (1 sample in 16 per lane).
//
// Negative controls (defines): NEG_TAP=<value> writes lane 3's centre tap in
// phase 4 as that value while declaring 65536 (65535 and 65538 in the ladder).

module tb_fir_phase;

  localparam NC = 21, CW = 18;
  localparam CENTER = (NC - 1) / 2;

  reg clk = 1'b0, a_clk = 1'b0;
  always #4 clk   = ~clk;              // divclk, 125 MHz
  always #5 a_clk = ~a_clk;            // AXI, 100 MHz
  reg a_rstn = 1'b0;
  integer f;                           // the record

  // ------------------------------------------------------------ AXI masters
  reg  [1:0]  awvalid = 0, wvalid = 0, arvalid = 0;
  reg  [15:0] awaddr = 0, araddr = 0;
  reg  [31:0] wdata = 0;
  wire [1:0]  awready, wready, bvalid, arready, rvalid;
  wire [31:0] rdata [0:1];

  wire [8*NC*CW-1:0] fc0, fc1;
  wire               fsel;
  wire [4:0]         ffrac;
  wire [4*CW-1:0]    pa0, pb0, pa1, pb1;
  wire               psel;
  wire [4:0]         pfrac;

  axi_fir_ctrl #(.NUM_CHANNELS(8), .NUM_COEFF(NC), .COEFF_WIDTH(CW)) fctl (
    .coeff_flat0(fc0), .coeff_flat1(fc1), .active_sel(fsel), .coeff_frac(ffrac),
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn),
    .s_axi_awvalid(awvalid[0]), .s_axi_awaddr(awaddr), .s_axi_awprot(3'd0), .s_axi_awready(awready[0]),
    .s_axi_wvalid(wvalid[0]), .s_axi_wdata(wdata), .s_axi_wstrb(4'hf), .s_axi_wready(wready[0]),
    .s_axi_bvalid(bvalid[0]), .s_axi_bresp(), .s_axi_bready(1'b1),
    .s_axi_arvalid(arvalid[0]), .s_axi_araddr(araddr), .s_axi_arprot(3'd0), .s_axi_arready(arready[0]),
    .s_axi_rvalid(rvalid[0]), .s_axi_rresp(), .s_axi_rdata(rdata[0]), .s_axi_rready(1'b1));

  axi_phase_ctrl #(.COEFF_WIDTH(CW), .COEFF_FRAC(16)) pctl (
    .active_sel(psel), .coeff_frac_o(pfrac),
    .a_bank0(pa0), .b_bank0(pb0), .a_bank1(pa1), .b_bank1(pb1),
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn),
    .s_axi_awaddr(awaddr), .s_axi_awprot(3'd0), .s_axi_awvalid(awvalid[1]), .s_axi_awready(awready[1]),
    .s_axi_wdata(wdata), .s_axi_wstrb(4'hf), .s_axi_wvalid(wvalid[1]), .s_axi_wready(wready[1]),
    .s_axi_bresp(), .s_axi_bvalid(bvalid[1]), .s_axi_bready(1'b1),
    .s_axi_araddr(araddr), .s_axi_arprot(3'd0), .s_axi_arvalid(arvalid[1]), .s_axi_arready(arready[1]),
    .s_axi_rdata(rdata[1]), .s_axi_rresp(), .s_axi_rvalid(rvalid[1]), .s_axi_rready(1'b1));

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

  task rd(input integer b, input [15:0] a);
    begin
      @(posedge a_clk);
      araddr <= a; arvalid[b] <= 1'b1;
      @(posedge a_clk); while (!arready[b]) @(posedge a_clk);
      arvalid[b] <= 1'b0;
      while (!rvalid[b]) @(posedge a_clk);
      $fwrite(f, "R %0d %h %h\n", b, a, rdata[b]);
    end
  endtask

  // ------------------------------------------------------------ datapaths
  reg  [15:0] x [0:7];
  wire [15:0] fo [0:7], po [0:7], cfo [0:7], cpo [0:7];
  wire [7:0]  fsat, psat;
  wire        valid = 1'b1;

  fir_bank #(.NUM_COEFF(NC), .COEFF_WIDTH(CW)) fir (
    .clk(clk),
    .valid_0(valid), .valid_1(valid), .valid_2(valid), .valid_3(valid),
    .valid_4(valid), .valid_5(valid), .valid_6(valid), .valid_7(valid),
    .din_0(x[0]), .din_1(x[1]), .din_2(x[2]), .din_3(x[3]),
    .din_4(x[4]), .din_5(x[5]), .din_6(x[6]), .din_7(x[7]),
    .coeff_flat0(fc0), .coeff_flat1(fc1), .active_sel(fsel), .coeff_frac(ffrac),
    .dout_fir_0(fo[0]), .dout_fir_1(fo[1]), .dout_fir_2(fo[2]), .dout_fir_3(fo[3]),
    .dout_fir_4(fo[4]), .dout_fir_5(fo[5]), .dout_fir_6(fo[6]), .dout_fir_7(fo[7]),
    .sat_0(fsat[0]), .sat_1(fsat[1]), .sat_2(fsat[2]), .sat_3(fsat[3]),
    .sat_4(fsat[4]), .sat_5(fsat[5]), .sat_6(fsat[6]), .sat_7(fsat[7]));

  phase_bank #(.COEFF_WIDTH(CW), .COEFF_FRAC(16)) phs (
    .clk(clk), .rstn(1'b1), .valid_in(valid),
    .din_0(fo[0]), .din_1(fo[1]), .din_2(fo[2]), .din_3(fo[3]),
    .din_4(fo[4]), .din_5(fo[5]), .din_6(fo[6]), .din_7(fo[7]),
    .active_sel(psel), .coeff_frac(pfrac),
    .a_bank0(pa0), .b_bank0(pb0), .a_bank1(pa1), .b_bank1(pb1),
    .valid_out(),
    .dout_0(po[0]), .dout_1(po[1]), .dout_2(po[2]), .dout_3(po[3]),
    .dout_4(po[4]), .dout_5(po[5]), .dout_6(po[6]), .dout_7(po[7]),
    .sat_0(psat[0]), .sat_1(psat[1]), .sat_2(psat[2]), .sat_3(psat[3]),
    .sat_4(psat[4]), .sat_5(psat[5]), .sat_6(psat[6]), .sat_7(psat[7]));

  crpa_fir_bank #(.NUM_COEFF(NC), .COEFF_WIDTH(CW)) cfir (
    .clk(clk),
    .valid_0(valid), .valid_1(valid), .valid_2(valid), .valid_3(valid),
    .valid_4(valid), .valid_5(valid), .valid_6(valid), .valid_7(valid),
    .din_0(x[0]), .din_1(x[1]), .din_2(x[2]), .din_3(x[3]),
    .din_4(x[4]), .din_5(x[5]), .din_6(x[6]), .din_7(x[7]),
    .coeff_flat0(fc0), .coeff_flat1(fc1), .active_sel(fsel), .coeff_frac(ffrac),
    .dout_fir_0(cfo[0]), .dout_fir_1(cfo[1]), .dout_fir_2(cfo[2]), .dout_fir_3(cfo[3]),
    .dout_fir_4(cfo[4]), .dout_fir_5(cfo[5]), .dout_fir_6(cfo[6]), .dout_fir_7(cfo[7]));

  crpa_phase_bank #(.COEFF_WIDTH(CW), .COEFF_FRAC(16)) cphs (
    .clk(clk), .rstn(1'b1), .valid_in(valid),
    .din_0(cfo[0]), .din_1(cfo[1]), .din_2(cfo[2]), .din_3(cfo[3]),
    .din_4(cfo[4]), .din_5(cfo[5]), .din_6(cfo[6]), .din_7(cfo[7]),
    .active_sel(psel), .coeff_frac(pfrac),
    .a_bank0(pa0), .b_bank0(pb0), .a_bank1(pa1), .b_bank1(pb1),
    .valid_out(),
    .dout_0(cpo[0]), .dout_1(cpo[1]), .dout_2(cpo[2]), .dout_3(cpo[3]),
    .dout_4(cpo[4]), .dout_5(cpo[5]), .dout_6(cpo[6]), .dout_7(cpo[7]));

  // ------------------------------------------------------------ stimulus
  integer phase = 0, rs = 117, beats = 0;
  integer k, c;                // host tasks only
  integer xi, t;               // stimulus, record only

  function [15:0] sample(input integer dummy);
    reg [3:0] pick;
    begin
      pick = $random(rs);
      if (pick == 0) begin
        case ({$random(rs)} % 4)
          0: sample = 16'h8000;  1: sample = 16'h8001;
          2: sample = 16'h7fff;  default: sample = 16'h0000;
        endcase
      end else sample = $random(rs);
    end
  endfunction

  initial for (xi = 0; xi < 8; xi = xi + 1) x[xi] = 16'd0;
  always @(posedge clk) for (xi = 0; xi < 8; xi = xi + 1) x[xi] <= sample(0);

  always @(negedge clk) if (phase != 0) begin
    $fwrite(f, "B %0d", phase);
    for (t = 0; t < 8; t = t + 1) $fwrite(f, " %h", x[t]);
    for (t = 0; t < 8; t = t + 1) $fwrite(f, " %h", fo[t]);
    $fwrite(f, " %h", fsat);
    for (t = 0; t < 8; t = t + 1) $fwrite(f, " %h", po[t]);
    $fwrite(f, " %h", psat);
    for (t = 0; t < 8; t = t + 1) $fwrite(f, " %h", cfo[t]);
    for (t = 0; t < 8; t = t + 1) $fwrite(f, " %h", cpo[t]);
    $fwrite(f, "\n");
    beats = beats + 1;
  end

  // ------------------------------------------------------------ host
  reg [CW-1:0] tap [0:7][0:NC-1];        // the set a phase is meant to run
  reg [CW-1:0] pa [0:3], pb [0:3];
  reg          fbank = 1'b0, pbank = 1'b0;   // the active banks

  task ident;
    begin
      for (c = 2; c < 8; c = c + 1) for (k = 0; k < NC; k = k + 1)
        tap[c][k] = (k == CENTER) ? 18'd65536 : 18'd0;
      for (c = 0; c < 4; c = c + 1) begin pa[c] = 18'd65536; pb[c] = 18'd0; end
    end
  endtask

  // Write the set into the inactive banks, declare it, flip both CTRLs.
  task load(input integer next, input integer neg_lane3);
    reg [CW-1:0] v;
    begin
      phase = 0;
      for (c = 2; c < 8; c = c + 1) begin
        $fwrite(f, "F %0d %0d", next, c);
        for (k = 0; k < NC; k = k + 1) begin
          v = tap[c][k];
`ifdef NEG_TAP
          if (neg_lane3 && c == 3 && k == CENTER) v = `NEG_TAP;
`endif
          wr(0, 16'h8000 + c * 16'h100 + (!fbank) * 16'h80 + 4 * k, {{14{v[CW-1]}}, v});
          $fwrite(f, " %h", tap[c][k]);
        end
        $fwrite(f, "\n");
      end
      for (c = 0; c < 4; c = c + 1) begin
        wr(1, 16'h8000 + c * 16'h100 + (!pbank) * 16'h80, {{14{pa[c][CW-1]}}, pa[c]});
        wr(1, 16'h8000 + c * 16'h100 + (!pbank) * 16'h80 + 4, {{14{pb[c][CW-1]}}, pb[c]});
        $fwrite(f, "P %0d %0d %h %h\n", next, c, pa[c], pb[c]);
      end
      fbank = !fbank; pbank = !pbank;
      wr(0, 16'h000c, {31'd0, fbank});
      wr(1, 16'h000c, {31'd0, pbank});
      rd(0, 16'h000c); rd(1, 16'h000c);
      beats = 0;
      phase = next;
    end
  endtask

  task run(input integer n);
    begin while (beats < n) @(posedge clk); end
  endtask

  function [CW-1:0] rnd_coeff(input integer lim);
    integer r;
    begin r = ($random(rs) % (lim + 1)); rnd_coeff = r; end
  endfunction

  initial begin
    f = $fopen("lines.txt", "w");
    repeat (20) @(posedge a_clk);
    a_rstn = 1'b1;
    repeat (5) @(posedge a_clk);
    // reset values: IDs, CFG, CTRL, every FIR tap of lanes 2..7 in both
    // banks, every PHASE a and b in both banks
    rd(0, 16'h0000); rd(0, 16'h0008); rd(0, 16'h000c);
    rd(1, 16'h0000); rd(1, 16'h0008); rd(1, 16'h000c);
    for (c = 2; c < 8; c = c + 1) for (k = 0; k < NC; k = k + 1) begin
      rd(0, 16'h8000 + c * 16'h100 + 4 * k); rd(0, 16'h8080 + c * 16'h100 + 4 * k);
    end
    for (c = 0; c < 4; c = c + 1) begin
      rd(1, 16'h8000 + c * 16'h100); rd(1, 16'h8004 + c * 16'h100);
      rd(1, 16'h8080 + c * 16'h100); rd(1, 16'h8084 + c * 16'h100);
    end

    // 1: reset values, nothing written; declared as identity
    ident;
    for (c = 2; c < 8; c = c + 1) begin
      $fwrite(f, "F 1 %0d", c);
      for (k = 0; k < NC; k = k + 1) $fwrite(f, " %h", tap[c][k]);
      $fwrite(f, "\n");
    end
    for (c = 0; c < 4; c = c + 1) $fwrite(f, "P 1 %0d %h %h\n", c, pa[c], pb[c]);
    beats = 0; phase = 1; run(6000);

    // 2: random
    for (c = 2; c < 8; c = c + 1) for (k = 0; k < NC; k = k + 1) tap[c][k] = rnd_coeff(20000);
    for (c = 0; c < 4; c = c + 1) begin pa[c] = rnd_coeff(49152); pb[c] = rnd_coeff(49152); end
    load(2, 0); run(8000);

    // 3: gain above 1
    ident;
    tap[2][CENTER] = 18'd98304; tap[3][CENTER] = 18'd98304;          // 1.5
    pa[0] = -18'sd65536;                                               // -1
    pa[2] = 18'd98304;                                                 // 1.5
    pa[3] = 18'd65536; pb[3] = 18'd65536;                              // 1.41
    load(3, 0); run(8000);

    // 4: identity, written by the host
    ident;
    load(4, 1); run(6000);

    phase = 0;
    @(negedge clk);
    $fclose(f);
`ifdef NEG_TAP
    $display("TB: NEG_TAP lane 3 centre tap %0d in phase 4", `NEG_TAP);
`else
    $display("TB: nominal bench");
`endif
    $finish;
  end

endmodule
