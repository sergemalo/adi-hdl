`timescale 1ns/1ps
// ARGUS-115, rung D.2: CRPA's iq_override behind its axi_iq_ctrl, as one
// chain would use them (RX: divclk, valid = util_wfifo dout_valid_0).
//
// The bench only drives and records. iqo_sim.py checks everything, against
// its own LFSR model: every beat (valid = 1) is written to beats.txt as
// "B phase din0..din7 dout0..dout7" (hex), every register access to
// regs.txt as "W addr data" or "R addr data".
//
// Phases (each starts and ends with valid held at 0 while CTRL crosses into
// clk, so no beat straddles a change):
//   1 idle after reset (CTRL 0, passthrough,    5 hold again (restart)
//     the DC and seed writes included)
//   2 DC, a distinct full-scale value per lane  6 LFSR from the seeds again
//   3 hold: every lane at its seed              7 idle again (CTRL 0)
//   4 LFSR from the seeds, one full period and more
//
// din changes every clock, valid is random (about 60 %), as the lanes of a
// real chain are not valid on every clock.
//
// Negative controls (defines):
//   NEG_SKIP  phase 4 loses beat 1000 (valid, not recorded): every lane's
//             pattern skips one sample, as a sample lost downstream would.
//   NEG_PASS  phase 1: lane 5's output is its input with bit 0 flipped.

module tb_iq_override;

  localparam integer IDLE_BEATS = 3000;
  localparam integer LFSR_BEATS = 65535 + 4000;
  localparam integer SHORT      = 2000;

  reg a_clk = 1'b0;
  reg clk   = 1'b0;
  always #5     a_clk = ~a_clk;     // 100 MHz AXI
  always #4.069 clk   = ~clk;       // 122.88 MHz, unrelated to a_clk
  reg a_rstn = 1'b0;

  // ------------------------------------------------------------- AXI-Lite
  reg         s_awvalid = 1'b0, s_wvalid = 1'b0, s_arvalid = 1'b0;
  reg  [15:0] s_awaddr = 16'd0, s_araddr = 16'd0;
  reg  [31:0] s_wdata = 32'd0;
  wire        s_awready, s_wready, s_bvalid, s_arready, s_rvalid;
  wire [31:0] s_rdata;

  wire                override_en, pattern_mode, pattern_hold;
  wire [8*16-1:0]     dc_flat, seed_flat;

  axi_iq_ctrl ctrl (
    .override_en(override_en), .pattern_mode(pattern_mode), .pattern_hold(pattern_hold),
    .dc_flat(dc_flat), .seed_flat(seed_flat),
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn),
    .s_axi_awvalid(s_awvalid), .s_axi_awaddr(s_awaddr), .s_axi_awprot(3'd0), .s_axi_awready(s_awready),
    .s_axi_wvalid(s_wvalid), .s_axi_wdata(s_wdata), .s_axi_wstrb(4'hf), .s_axi_wready(s_wready),
    .s_axi_bvalid(s_bvalid), .s_axi_bresp(), .s_axi_bready(1'b1),
    .s_axi_arvalid(s_arvalid), .s_axi_araddr(s_araddr), .s_axi_arprot(3'd0), .s_axi_arready(s_arready),
    .s_axi_rvalid(s_rvalid), .s_axi_rresp(), .s_axi_rdata(s_rdata), .s_axi_rready(1'b1));

  // ------------------------------------------------------------- datapath
  reg  [15:0] din [0:7];
  wire [15:0] dout [0:7];
  reg         valid = 1'b0;

  iq_override dut (
    .clk(clk), .valid(valid),
    .din_0(din[0]), .din_1(din[1]), .din_2(din[2]), .din_3(din[3]),
    .din_4(din[4]), .din_5(din[5]), .din_6(din[6]), .din_7(din[7]),
    .override_en(override_en), .pattern_mode(pattern_mode), .pattern_hold(pattern_hold),
    .dc_flat(dc_flat), .seed_flat(seed_flat),
    .dout_0(dout[0]), .dout_1(dout[1]), .dout_2(dout[2]), .dout_3(dout[3]),
    .dout_4(dout[4]), .dout_5(dout[5]), .dout_6(dout[6]), .dout_7(dout[7]));

  integer dseed = 115, vseed = 7;
  integer k, j, r;          // one loop variable per process
  initial for (r = 0; r < 8; r = r + 1) din[r] = 16'd0;

  reg valid_en = 1'b0;
  always @(posedge clk) begin
    for (k = 0; k < 8; k = k + 1) din[k] <= $random(dseed);
    valid <= valid_en && (({$random(vseed)} % 100) < 60);
  end

  // ------------------------------------------------------------- recording
  integer fb, fr;
  integer phase = 0;
  integer beats = 0;           // beats recorded in the current phase
  reg     skipped = 1'b0;

  // Sampled at the falling edge: din, dout and valid are stable, and the beat
  // is the one the next rising edge consumes.
  always @(negedge clk) begin
    if (valid && phase != 0) begin
`ifdef NEG_SKIP
      if (phase == 4 && beats == 1000 && !skipped) begin
        skipped = 1'b1;        // lost: not recorded, the LFSR still advances
      end else
`endif
      begin
        $fwrite(fb, "B %0d %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h\n", phase,
                din[0], din[1], din[2], din[3], din[4], din[5], din[6], din[7],
                dout[0], dout[1], dout[2], dout[3], dout[4], dout[5], dout[6], dout[7]);
        beats = beats + 1;
      end
    end
  end

`ifdef NEG_PASS
  wire [15:0] din5 = din[5];
  initial begin
    wait (phase == 1);
    force dut.dout_5 = din5 ^ 16'h0001;
    wait (phase == 2);
    release dut.dout_5;
  end
`endif

  task wr(input [15:0] a, input [31:0] d);
    begin
      @(posedge a_clk);
      s_awaddr <= a; s_awvalid <= 1'b1; s_wdata <= d; s_wvalid <= 1'b1;
      fork
        begin @(posedge a_clk); while (!s_awready) @(posedge a_clk); s_awvalid <= 1'b0; end
        begin @(posedge a_clk); while (!s_wready) @(posedge a_clk); s_wvalid <= 1'b0; end
      join
      while (!s_bvalid) @(posedge a_clk);
      $fwrite(fr, "W %h %h\n", a, d);
    end
  endtask

  task rd(input [15:0] a);
    begin
      @(posedge a_clk);
      s_araddr <= a; s_arvalid <= 1'b1;
      @(posedge a_clk); while (!s_arready) @(posedge a_clk);
      s_arvalid <= 1'b0;
      while (!s_rvalid) @(posedge a_clk);
      $fwrite(fr, "R %h %h\n", a, s_rdata);
    end
  endtask

  task read_all;
    begin
      rd(16'h000); rd(16'h004); rd(16'h008); rd(16'h00c); rd(16'h060); rd(16'h0a0);
      for (r = 0; r < 8; r = r + 1) begin rd(16'h040 + 4*r); rd(16'h080 + 4*r); end
    end
  endtask

  // Stop the beats, write CTRL, let it cross into clk (2 flops, plus the
  // value and seed register), then start the next phase.
  task set_ctrl(input [31:0] v, input integer next);
    begin
      valid_en = 1'b0;
      repeat (4) @(posedge clk);
      phase = 0;
      wr(16'h008, v);
      rd(16'h008);
      repeat (8) @(posedge clk);
      beats = 0;
      phase = next;
      valid_en = 1'b1;
    end
  endtask

  task run(input integer n);
    begin
      while (beats < n) @(posedge clk);
    end
  endtask

  // Full-scale and corner values: 0x7fff, 0x8000, 0xffff, 0x0000 among them.
  reg [15:0] dcv  [0:7];
  reg [15:0] seed [0:7];
  initial begin
    dcv[0] = 16'h7fff; dcv[1] = 16'h8000; dcv[2] = 16'h0000; dcv[3] = 16'hffff;
    dcv[4] = 16'h1234; dcv[5] = 16'ha5a5; dcv[6] = 16'h0001; dcv[7] = 16'h7ff0;
    // lane 0's seed is 0: it must program as 1
    seed[0] = 16'h0000; seed[1] = 16'hffff; seed[2] = 16'h8000; seed[3] = 16'h0001;
    seed[4] = 16'hace1; seed[5] = 16'h1234; seed[6] = 16'h7fff; seed[7] = 16'hb400;
  end

  initial begin
    fb = $fopen("beats.txt", "w");
    fr = $fopen("regs.txt", "w");
    repeat (20) @(posedge a_clk);
    a_rstn = 1'b1;
    repeat (5) @(posedge a_clk);
    read_all;                                      // reset values

    set_ctrl(32'h0, 1);  run(IDLE_BEATS);          // 1 idle
    for (j = 0; j < 8; j = j + 1) begin
      wr(16'h040 + 4*j, {16'h0, dcv[j]});
      wr(16'h080 + 4*j, {16'h0, seed[j]});
    end
    read_all;
    set_ctrl(32'h1, 2);  run(SHORT);               // 2 DC
    set_ctrl(32'h7, 3);  run(SHORT);               // 3 hold
    set_ctrl(32'h3, 4);  run(LFSR_BEATS);          // 4 LFSR
    set_ctrl(32'h7, 5);  run(SHORT);               // 5 hold again
    set_ctrl(32'h3, 6);  run(SHORT);               // 6 LFSR again
    set_ctrl(32'h0, 7);  run(IDLE_BEATS);          // 7 idle
    valid_en = 1'b0;
    repeat (4) @(posedge clk);
    phase = 0;
    read_all;
    $fclose(fb); $fclose(fr);
`ifdef NEG_SKIP
    $display("TB: NEG_SKIP, phase 4 beat 1000 lost");
`elsif NEG_PASS
    $display("TB: NEG_PASS, lane 5 bit 0 flipped in phase 1");
`else
    $display("TB: nominal");
`endif
    $finish;
  end

endmodule
