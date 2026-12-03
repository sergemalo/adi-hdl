`timescale 1ns/1ps
// ARGUS-116, rung D.1: rx_shift_clip. The bench only drives and records;
// rsc_sim.py checks everything against its own model.
//
// Every clock is recorded at the falling edge, as one line:
//   L phase valid clear din0..din7 dout0..dout7 flags count0..count7   (hex)
// flags and counts are the state after the previous rising edges; valid,
// clear and din are what the next rising edge takes. A count the bench sets
// directly is recorded first as "D lane value".
//
// Phases:
//   1 sweep, sign extension on:  each lane every 12-bit code, [15:12] = sign
//   2 sweep, sign extension off: the same, [15:12] = 0
//   3 sweep, random [15:12]
//   4 random: valid about 60 %, din random with rail codes injected, clear
//     pulses; plus a clear on a valid beat with every lane at a rail, and
//     every lane at a rail with valid low
//   5 saturation: every count set to 0xfffffff0, then rails on every beat,
//     past 2^32 - 1; then a clear
// Lane k's sweep starts at code 512 k, so the lanes differ on every beat.

module tb_rx_shift_clip;

  reg clk = 1'b0;
  always #4 clk = ~clk;              // 125 MHz: divclk at 1R1T, 61.44 MSPS (8 ns)

  reg         valid = 1'b0, clear = 1'b0;
  reg  [15:0] din [0:7];
  wire [15:0] dout [0:7];
  wire [7:0]  flag;
  wire [255:0] cnt;

  rx_shift_clip dut (
    .clk(clk), .valid(valid), .clear(clear),
    .din_0(din[0]), .din_1(din[1]), .din_2(din[2]), .din_3(din[3]),
    .din_4(din[4]), .din_5(din[5]), .din_6(din[6]), .din_7(din[7]),
    .dout_0(dout[0]), .dout_1(dout[1]), .dout_2(dout[2]), .dout_3(dout[3]),
    .dout_4(dout[4]), .dout_5(dout[5]), .dout_6(dout[6]), .dout_7(dout[7]),
    .clip_flag(flag), .clip_count_flat(cnt));

  integer f, phase = 0, k, n, code, rs = 116;

  initial for (k = 0; k < 8; k = k + 1) din[k] = 16'd0;

  always @(negedge clk) if (phase != 0)
    $fwrite(f, "L %0d %0d %0d %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h %h\n",
            phase, valid, clear,
            din[0], din[1], din[2], din[3], din[4], din[5], din[6], din[7],
            dout[0], dout[1], dout[2], dout[3], dout[4], dout[5], dout[6], dout[7], flag,
            cnt[31:0], cnt[63:32], cnt[95:64], cnt[127:96],
            cnt[159:128], cnt[191:160], cnt[223:192], cnt[255:224]);

  // inputs change 1 ns after the rising edge
  task next; begin @(posedge clk); #1; end endtask

  function [15:0] word(input [11:0] c, input integer mode);   // 0 sign, 1 zero, 2 random
    reg [3:0] hi;
    begin
      hi = (mode == 0) ? {4{c[11]}} : (mode == 1) ? 4'h0 : $random(rs);
      word = {hi, c};
    end
  endfunction

  task sweep(input integer mode);
    begin
      for (code = 0; code < 4096; code = code + 1) begin
        valid = 1'b1;
        for (k = 0; k < 8; k = k + 1) din[k] = word(code + 512 * k, mode);
        next;
      end
    end
  endtask

  task all_rails(input integer v, input integer c);
    begin
      valid = v; clear = c;
      for (k = 0; k < 8; k = k + 1) din[k] = word((k & 1) ? 12'h800 : 12'h7ff, k % 3);
      next;
      clear = 1'b0;
    end
  endtask

  initial begin
    f = $fopen("lines.txt", "w");
    repeat (4) @(posedge clk); #1;

    phase = 1; sweep(0);
    phase = 2; sweep(1);
    phase = 3; sweep(2);

    phase = 4;
    for (n = 0; n < 40000; n = n + 1) begin
      valid = ({$random(rs)} % 100) < 60;
      clear = ({$random(rs)} % 3000) == 0;
      for (k = 0; k < 8; k = k + 1)
        din[k] = (({$random(rs)} % 16) == 0) ? word(({$random(rs)} % 2) ? 12'h7ff : 12'h800, 2)
                                             : $random(rs);
      next;
      if (n == 10000) all_rails(1, 1);       // a clip on the clear beat
      if (n == 20000) all_rails(0, 0);       // rails, valid low
    end
    clear = 1'b0;

    phase = 5;
    valid = 1'b0;
    next;
    @(negedge clk); #1;                      // after that clock's line, which has valid 0
    for (k = 0; k < 8; k = k + 1) $fwrite(f, "D %0d fffffff0\n", k);
    dut.g_lane[0].count = 32'hfffffff0; dut.g_lane[1].count = 32'hfffffff0;
    dut.g_lane[2].count = 32'hfffffff0; dut.g_lane[3].count = 32'hfffffff0;
    dut.g_lane[4].count = 32'hfffffff0; dut.g_lane[5].count = 32'hfffffff0;
    dut.g_lane[6].count = 32'hfffffff0; dut.g_lane[7].count = 32'hfffffff0;
    next;
    for (n = 0; n < 40; n = n + 1) all_rails(1, 0);
    valid = 1'b0; next;
    clear = 1'b1; next; clear = 1'b0;
    repeat (10) next;
    phase = 0;
    @(negedge clk);
    $fclose(f);
`ifdef RX_SHIFT_CLIP_FAULT_SIGN15
    $display("TB: FAULT_SIGN15");
`elsif RX_SHIFT_CLIP_FAULT_WORD_CLIP
    $display("TB: FAULT_WORD_CLIP");
`elsif RX_SHIFT_CLIP_FAULT_THR_POS
    $display("TB: FAULT_THR_POS");
`elsif RX_SHIFT_CLIP_FAULT_THR_NEG
    $display("TB: FAULT_THR_NEG");
`elsif RX_SHIFT_CLIP_FAULT_WRAP
    $display("TB: FAULT_WRAP");
`elsif RX_SHIFT_CLIP_FAULT_CLEAR_RACE
    $display("TB: FAULT_CLEAR_RACE");
`else
    $display("TB: nominal");
`endif
    $finish;
  end

endmodule
