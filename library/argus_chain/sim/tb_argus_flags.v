`timescale 1ns/1ps
// ARGUS-118, ARGUS-119, rung D.4: argus_flags, with rx_shift_clip feeding its clip
// ports as in the RX chain. The bench only drives and records; afl_sim.py
// checks everything against its own model.
//
// Clocks: s_axi_aclk 100 MHz; rx_clk = divclk = fs, tx_clk = l_clk = 4 fs, at
// fs = 61.44 MSPS (or 30.72 with ARGUS_FLAGS_TB_SLOW). The three are
// unrelated: the edges slide past each other.
//
// Record, one event per line (times in ns, at the clock edge that takes it):
//   E t dom bit            a one-clock pulse on sat bit `bit` (dom 0 RX, 1 TX)
//   K t mask               a valid beat at the ADC rail on the lanes in mask
//   W t0 t1 addr data      AXI write: awvalid raised at t0, bvalid seen at t1
//   R t0 t1 addr data      AXI read: arvalid raised at t0, data taken at t1
//   S t w0 .. w14          tx_chk_status takes these words
//   X t dom [len]          a clear pulse out: dom 0 rx_clip_clear, 1 tx_chk_clear
//                          with tx_chk_length (hex) on the clock after it
//   G t on                 tx_clk stopped (0) or running again (1)
//
// Phases (each starts and ends with every flag clear):
//   1 registers after reset
//   2 every sat bit: one-clock pulses, then W1C one bit at a time, writes of
//     0 and of partial masks between
//   3 an event on the source clock just before a W1C write starts
//   4 clip: rails on rx_shift_clip, counts read quiet and live, shared clear
//     by bit 7, bit 0, 0xff, and a write of 0
//   5 TX checker words, TX_CHK_LENGTH and TX_CHK_CTRL
//   6 tx_clk stopped with a TX_SAT clear in flight
//   7 random: pulses on every bit, rails, writes with random masks, polls
//     and reads, all concurrent

module tb_argus_flags;

`ifdef ARGUS_FLAGS_TB_SLOW
  localparam real RX_HALF = 16.276, TX_HALF = 4.069;     // 30.72 MSPS
`else
  localparam real RX_HALF = 8.138,  TX_HALF = 2.0345;    // 61.44 MSPS
`endif

  reg a_clk = 1'b0, rx_clk = 1'b0, tx_clk = 1'b0, tx_run = 1'b1;
  always #5 a_clk = ~a_clk;
  initial begin #1.7; forever #(RX_HALF) rx_clk = ~rx_clk; end
  initial begin #3.1; forever begin #(TX_HALF); if (tx_run) tx_clk = ~tx_clk; end end
  reg a_rstn = 1'b0;
  integer f;

  // ------------------------------------------------------------ DUT
  reg  [15:0]  rx_sat = 16'd0, tx_sat = 16'd0;
  reg  [479:0] tx_chk = 480'd0;
  wire [63:0]  tx_chk_length;
  wire         rx_clip_clear, tx_chk_clear;
  wire [7:0]   clip_flag;
  wire [255:0] clip_cnt;

  reg          valid = 1'b0;
  reg  [15:0]  din [0:7];
  wire [15:0]  dout [0:7];

  reg         awvalid = 0, wvalid = 0, arvalid = 0;
  reg  [15:0] awaddr = 0, araddr = 0;
  reg  [31:0] wdata = 0;
  wire        awready, wready, bvalid, arready, rvalid;
  wire [31:0] rdata;

  rx_shift_clip i_rsc (
    .clk(rx_clk), .valid(valid), .clear(rx_clip_clear),
    .din_0(din[0]), .din_1(din[1]), .din_2(din[2]), .din_3(din[3]),
    .din_4(din[4]), .din_5(din[5]), .din_6(din[6]), .din_7(din[7]),
    .dout_0(dout[0]), .dout_1(dout[1]), .dout_2(dout[2]), .dout_3(dout[3]),
    .dout_4(dout[4]), .dout_5(dout[5]), .dout_6(dout[6]), .dout_7(dout[7]),
    .clip_flag(clip_flag), .clip_count_flat(clip_cnt));

  argus_flags dut (
    .rx_clk(rx_clk),
    .rx_fir_sat_0(rx_sat[0]), .rx_fir_sat_1(rx_sat[1]), .rx_fir_sat_2(rx_sat[2]), .rx_fir_sat_3(rx_sat[3]),
    .rx_fir_sat_4(rx_sat[4]), .rx_fir_sat_5(rx_sat[5]), .rx_fir_sat_6(rx_sat[6]), .rx_fir_sat_7(rx_sat[7]),
    .rx_phs_sat_0(rx_sat[8]), .rx_phs_sat_1(rx_sat[9]), .rx_phs_sat_2(rx_sat[10]), .rx_phs_sat_3(rx_sat[11]),
    .rx_phs_sat_4(rx_sat[12]), .rx_phs_sat_5(rx_sat[13]), .rx_phs_sat_6(rx_sat[14]), .rx_phs_sat_7(rx_sat[15]),
    .rx_clip_flag(clip_flag), .rx_clip_count_flat(clip_cnt), .rx_clip_clear(rx_clip_clear),
    .tx_clk(tx_clk),
    .tx_fir_sat_0(tx_sat[0]), .tx_fir_sat_1(tx_sat[1]), .tx_fir_sat_2(tx_sat[2]), .tx_fir_sat_3(tx_sat[3]),
    .tx_fir_sat_4(tx_sat[4]), .tx_fir_sat_5(tx_sat[5]), .tx_fir_sat_6(tx_sat[6]), .tx_fir_sat_7(tx_sat[7]),
    .tx_phs_sat_0(tx_sat[8]), .tx_phs_sat_1(tx_sat[9]), .tx_phs_sat_2(tx_sat[10]), .tx_phs_sat_3(tx_sat[11]),
    .tx_phs_sat_4(tx_sat[12]), .tx_phs_sat_5(tx_sat[13]), .tx_phs_sat_6(tx_sat[14]), .tx_phs_sat_7(tx_sat[15]),
    .tx_chk_status(tx_chk), .tx_chk_clear(tx_chk_clear), .tx_chk_length(tx_chk_length),
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn),
    .s_axi_awvalid(awvalid), .s_axi_awaddr(awaddr), .s_axi_awprot(3'd0), .s_axi_awready(awready),
    .s_axi_wvalid(wvalid), .s_axi_wdata(wdata), .s_axi_wstrb(4'hf), .s_axi_wready(wready),
    .s_axi_bvalid(bvalid), .s_axi_bresp(), .s_axi_bready(1'b1),
    .s_axi_arvalid(arvalid), .s_axi_araddr(araddr), .s_axi_arprot(3'd0), .s_axi_arready(arready),
    .s_axi_rvalid(rvalid), .s_axi_rresp(), .s_axi_rdata(rdata), .s_axi_rready(1'b1));

  localparam [15:0] ID = 16'h000, SCRATCH = 16'h004, RX_SAT = 16'h008, RX_CLIP = 16'h00C,
                    RX_CNT0 = 16'h010, RX_PEND = 16'h030, TX_SAT = 16'h034, TX_PEND = 16'h038,
                    TX_CTRL = 16'h040, TX_LEN = 16'h044, TX_CHK0 = 16'h04C;

  // ------------------------------------------------------------ recorders
  // every pulse and rail is recorded at the edge that takes it
  integer rb, tb, rl;          // recorder loops only
  always @(posedge rx_clk) begin
    for (rb = 0; rb < 16; rb = rb + 1)
      if (rx_sat[rb]) $fwrite(f, "E %0.3f 0 %0d\n", $realtime, rb);
    if (valid) begin : rails
      reg [7:0] m;
      m = 8'd0;
      for (rl = 0; rl < 8; rl = rl + 1)
        m[rl] = (din[rl][11:0] == 12'h7ff) || (din[rl][11:0] == 12'h800);
      if (m != 8'd0) $fwrite(f, "K %0.3f %h\n", $realtime, m);
    end
    if (rx_clip_clear) $fwrite(f, "X %0.3f 0\n", $realtime);
  end
  always @(posedge tx_clk) begin
    for (tb = 0; tb < 16; tb = tb + 1)
      if (tx_sat[tb]) $fwrite(f, "E %0.3f 1 %0d\n", $realtime, tb);
    if (tx_chk_clear) $fwrite(f, "X %0.3f 1 %h\n", $realtime, tx_chk_length);
  end

  // ------------------------------------------------------------ AXI master
  // one master; the bus tasks run in one process at a time (the lock)
  reg     bus = 1'b0;
  real    t0;
  reg [31:0] rv;

  task lock;   begin while (bus) @(posedge a_clk); bus = 1'b1; end endtask
  task unlock; begin bus = 1'b0; end endtask

  task wr(input [15:0] a, input [31:0] d);
    begin
      lock;
      @(posedge a_clk); #1;
      t0 = $realtime;
      awaddr = a; wdata = d; awvalid = 1'b1; wvalid = 1'b1;
      fork
        begin @(posedge a_clk); while (!awready) @(posedge a_clk); #1 awvalid = 1'b0; end
        begin @(posedge a_clk); while (!wready)  @(posedge a_clk); #1 wvalid  = 1'b0; end
      join
      while (!bvalid) @(posedge a_clk);
      $fwrite(f, "W %0.3f %0.3f %h %h\n", t0, $realtime, a, d);
      unlock;
    end
  endtask

  task rd(input [15:0] a);
    begin
      lock;
      @(posedge a_clk); #1;
      t0 = $realtime;
      araddr = a; arvalid = 1'b1;
      @(posedge a_clk); while (!arready) @(posedge a_clk);
      #1 arvalid = 1'b0;
      while (!rvalid) @(posedge a_clk);
      rv = rdata;
      $fwrite(f, "R %0.3f %0.3f %h %h\n", t0, $realtime, a, rv);
      unlock;
    end
  endtask

  // poll a PENDING bit until 0 (at most 400 reads)
  task wait_clear(input [15:0] a, input integer bit);
    integer n;
    begin
      n = 0;
      rd(a);
      while (rv[bit] && n < 400) begin rd(a); n = n + 1; end
    end
  endtask

  task settle; begin #4000; end endtask       // longer than any crossing

  // ------------------------------------------------------------ stimulus
  // one-clock pulses, driven 1 ns after an edge of their own clock
  task pulse(input integer dom, input integer bit);
    begin
      if (dom == 0) begin @(posedge rx_clk); #1 rx_sat[bit] = 1'b1; @(posedge rx_clk); #1 rx_sat[bit] = 1'b0; end
      else          begin @(posedge tx_clk); #1 tx_sat[bit] = 1'b1; @(posedge tx_clk); #1 tx_sat[bit] = 1'b0; end
    end
  endtask

  integer rs = 118;
  integer k, j, d, b, n, m;    // main process only

  initial for (k = 0; k < 8; k = k + 1) din[k] = 16'd0;

  task rail_beats(input integer cnt, input [7:0] lanes);   // valid beats, rails on lanes
    integer q, l;
    begin
      for (q = 0; q < cnt; q = q + 1) begin
        @(posedge rx_clk); #1;
        valid = 1'b1;
        for (l = 0; l < 8; l = l + 1)
          din[l] = lanes[l] ? (({$random(rs)} % 2) ? 16'h07ff : 16'hf800) : 16'h0123 + l;
      end
      @(posedge rx_clk); #1 valid = 1'b0;
    end
  endtask

  task read_all;
    integer q;
    begin
      rd(RX_SAT); rd(RX_CLIP); rd(RX_PEND); rd(TX_SAT); rd(TX_PEND);
      for (q = 0; q < 8; q = q + 1) rd(RX_CNT0 + 4 * q);
    end
  endtask

  // ------------------------------------------------------------ random phase
  reg  rnd = 1'b0;
  integer pr, pt, gr, gl;      // random generators only
  initial forever begin        // RX pulses
    @(posedge rx_clk);
    if (rnd && ({$random(pr)} % 600) == 0) begin
      #1 rx_sat[{$random(pr)} % 16] = 1'b1;
      @(posedge rx_clk); #1 rx_sat = 16'd0;
    end
  end
  initial forever begin        // TX pulses
    @(posedge tx_clk);
    if (rnd && ({$random(pt)} % 2400) == 0) begin
      #1 tx_sat[{$random(pt)} % 16] = 1'b1;
      @(posedge tx_clk); #1 tx_sat = 16'd0;
    end
  end
  initial forever begin        // rails
    @(posedge rx_clk);
    if (rnd) begin
      #1 valid = ({$random(gr)} % 10) < 7;
      for (gl = 0; gl < 8; gl = gl + 1)
        din[gl] = (({$random(gr)} % 400) == 0) ? 16'h07ff : $random(gr);
    end
  end

  initial begin
    pr = 1; pt = 2; gr = 3;
    f = $fopen("lines.txt", "w");
    repeat (10) @(posedge a_clk);
    a_rstn = 1'b1;
    #200;

    // ---------------------------------------------------------- 1 registers
    $fwrite(f, "P 1\n");
    rd(ID); rd(SCRATCH);
    wr(SCRATCH, 32'h5a5a_c3c3); rd(SCRATCH);
    wr(SCRATCH, 32'h0000_0118); rd(SCRATCH);
    read_all;
    rd(TX_CTRL); rd(16'h03C); rd(16'h088); rd(16'h100); rd(16'hfffc);
    for (k = 0; k < 15; k = k + 1) rd(TX_CHK0 + 4 * k);
    rd(TX_LEN); rd(TX_LEN + 4);
    wr(TX_LEN, 32'h1234_5678); rd(TX_LEN); rd(TX_LEN + 4);
    wr(TX_LEN + 4, 32'h0000_00a9); rd(TX_LEN); rd(TX_LEN + 4);

    // ---------------------------------------------------------- 2 every bit
    $fwrite(f, "P 2\n");
    for (d = 0; d < 2; d = d + 1) begin
      for (b = 0; b < 16; b = b + 1) pulse(d, b);
      settle;
      rd(d ? TX_SAT : RX_SAT);
      wr(d ? TX_SAT : RX_SAT, 32'd0);                   // a write of 0 clears nothing
      wait_clear(d ? TX_PEND : RX_PEND, 0);
      settle; rd(d ? TX_SAT : RX_SAT);
      wr(d ? TX_SAT : RX_SAT, 32'hffff_0000);           // nor do bits 31:16
      wait_clear(d ? TX_PEND : RX_PEND, 0);
      settle; rd(d ? TX_SAT : RX_SAT);
      for (j = 0; j < 16; j = j + 1) begin               // one bit at a time, scattered
        b = (j * 7 + 3) % 16;
        wr(d ? TX_SAT : RX_SAT, 32'd1 << b);
        wait_clear(d ? TX_PEND : RX_PEND, 0);
        rd(d ? TX_SAT : RX_SAT);
      end
      // partial masks: set all, clear 0x00ff, then 0xf000, then the rest
      for (b = 0; b < 16; b = b + 1) pulse(d, b);
      settle; rd(d ? TX_SAT : RX_SAT);
      wr(d ? TX_SAT : RX_SAT, 32'h0000_00ff); wait_clear(d ? TX_PEND : RX_PEND, 0); rd(d ? TX_SAT : RX_SAT);
      wr(d ? TX_SAT : RX_SAT, 32'h0000_f000); wait_clear(d ? TX_PEND : RX_PEND, 0); rd(d ? TX_SAT : RX_SAT);
      wr(d ? TX_SAT : RX_SAT, 32'h0000_0f00); wait_clear(d ? TX_PEND : RX_PEND, 0); rd(d ? TX_SAT : RX_SAT);
      settle; rd(d ? TX_SAT : RX_SAT);
    end

    // ---------------------------------------------------------- 3 just before
    // the event is taken on the source clock edge just before awvalid rises
    $fwrite(f, "P 3\n");
    for (d = 0; d < 2; d = d + 1)
      for (j = 0; j < 8; j = j + 1) begin
        b = (j * 5 + d) % 16;
        pulse(d, b); settle;
        rd(d ? TX_SAT : RX_SAT);
        @(posedge a_clk); #2;
        if (d == 0) begin rx_sat[b] = 1'b1; @(posedge rx_clk); #1 rx_sat[b] = 1'b0; end
        else        begin tx_sat[b] = 1'b1; @(posedge tx_clk); #1 tx_sat[b] = 1'b0; end
        wr(d ? TX_SAT : RX_SAT, 32'd1 << b);
        wait_clear(d ? TX_PEND : RX_PEND, 0);
        rd(d ? TX_SAT : RX_SAT);
        settle; rd(d ? TX_SAT : RX_SAT);
        // then one just after PENDING read 0: kept
        wr(d ? TX_SAT : RX_SAT, 32'd1 << b);
        wait_clear(d ? TX_PEND : RX_PEND, 0);
        pulse(d, b);
        settle; rd(d ? TX_SAT : RX_SAT);
        wr(d ? TX_SAT : RX_SAT, 32'd1 << b); wait_clear(d ? TX_PEND : RX_PEND, 0);
        settle; rd(d ? TX_SAT : RX_SAT);
      end

    // ---------------------------------------------------------- 4 clip
    $fwrite(f, "P 4\n");
    rail_beats(37, 8'b0000_0001); rail_beats(5, 8'b1010_0000); rail_beats(100, 8'b0101_0110);
    rail_beats(3, 8'b1000_0000);
    settle; read_all;
    wr(RX_CLIP, 32'd0); wait_clear(RX_PEND, 1); settle; read_all;          // clears nothing
    wr(RX_CLIP, 32'hffff_ff00); wait_clear(RX_PEND, 1); settle; read_all;  // nor bits 31:8
    wr(RX_CLIP, 32'h80); wait_clear(RX_PEND, 1); read_all;                 // bit 7 clears all
    rail_beats(9, 8'b1111_1111); settle; read_all;
    wr(RX_CLIP, 32'h01); wait_clear(RX_PEND, 1); read_all;                 // bit 0 clears all
    rail_beats(2, 8'b0001_0000); settle; read_all;
    // live: rails on every lane, every beat, while the counts are read
    fork
      rail_beats(3000, 8'hff);
      begin #3000; for (k = 0; k < 40; k = k + 1) rd(RX_CNT0 + 4 * (k % 8)); end
    join
    settle; read_all;
    // a rail on the beat just before the clear write starts
    @(posedge a_clk); #2;
    @(posedge rx_clk); #1 valid = 1'b1; din[3] = 16'h07ff;
    @(posedge rx_clk); #1 valid = 1'b0; din[3] = 16'h0;
    wr(RX_CLIP, 32'hff); wait_clear(RX_PEND, 1); read_all; settle; read_all;

    // ---------------------------------------------------------- 5 TX checker
    $fwrite(f, "P 5\n");
    for (j = 0; j < 4; j = j + 1) begin
      @(posedge tx_clk); #1;
      for (k = 0; k < 15; k = k + 1) tx_chk[32 * k +: 32] = $random(rs);
      $fwrite(f, "S %0.3f", $realtime);
      for (k = 0; k < 15; k = k + 1) $fwrite(f, " %h", tx_chk[32 * k +: 32]);
      $fwrite(f, "\n");
      settle;
      for (k = 0; k < 15; k = k + 1) rd(TX_CHK0 + 4 * k);
      rd(TX_CTRL);
    end
    // each arm carries the LENGTH written before it, not one written after
    for (j = 0; j < 3; j = j + 1) begin
      wr(TX_LEN, $random(rs)); wr(TX_LEN + 4, $random(rs));
      wr(TX_CTRL, 32'd1); wr(TX_LEN, $random(rs));
      wait_clear(TX_PEND, 1); settle; rd(TX_LEN); rd(TX_LEN + 4);
    end
    wr(TX_CTRL, 32'd0); wait_clear(TX_PEND, 1); settle;          // no arm
    wr(TX_CTRL, 32'hffff_fffe); wait_clear(TX_PEND, 1); settle;  // no arm
    wr(TX_CTRL, 32'd1); wait_clear(TX_PEND, 1); settle;          // one arm
    wr(TX_CTRL, 32'd1); wr(TX_CTRL, 32'd1);                      // back to back: two arms
    wait_clear(TX_PEND, 1); settle;

    // ---------------------------------------------------------- 6 tx_clk stopped
    $fwrite(f, "P 6\n");
    pulse(1, 6); pulse(1, 13); settle; rd(TX_SAT);
    @(posedge tx_clk); #0.5 tx_run = 1'b0;
    $fwrite(f, "G %0.3f 0\n", $realtime);
    #200;
    wr(TX_LEN, 32'h0000_0a0a); wr(TX_LEN + 4, 32'h0);
    wr(TX_SAT, 32'h0000_0040); wr(TX_CTRL, 32'd1);
    wr(TX_LEN, 32'h0000_0b0b);         // after the arm: not taken by it
    for (k = 0; k < 20; k = k + 1) begin rd(TX_PEND); #500; end
    rd(TX_SAT);
    $fwrite(f, "G %0.3f 1\n", $realtime);
    tx_run = 1'b1;
    wait_clear(TX_PEND, 0); wait_clear(TX_PEND, 1);
    rd(TX_SAT); settle; rd(TX_SAT);
    wr(TX_SAT, 32'hffff); wait_clear(TX_PEND, 0); settle; rd(TX_SAT);

    // ---------------------------------------------------------- 7 random
    $fwrite(f, "P 7\n");
    rnd = 1'b1;
    for (n = 0; n < 1500; n = n + 1) begin
      m = {$random(rs)} % 16;
      case ({$random(rs)} % 9)
        0: wr(RX_SAT, ({$random(rs)} % 3 == 0) ? 32'd0 : (32'd1 << m) | (({$random(rs)} % 2) ? $random(rs) : 0));
        1: wr(TX_SAT, ({$random(rs)} % 3 == 0) ? 32'd0 : (32'd1 << m) | (({$random(rs)} % 2) ? $random(rs) : 0));
        2: wr(RX_CLIP, ({$random(rs)} % 3 == 0) ? 32'd0 : 32'd1 << (m % 8));
        3: rd(RX_PEND);
        4: rd(TX_PEND);
        5: rd(RX_SAT);
        6: rd(TX_SAT);
        7: rd(RX_CLIP);
        8: rd(RX_CNT0 + 4 * (m % 8));
      endcase
      #({$random(rs)} % 400);
    end
    rnd = 1'b0;
    @(posedge rx_clk); #1 valid = 1'b0; rx_sat = 16'd0;
    settle;
    read_all;
    wr(RX_SAT, 32'hffff); wr(TX_SAT, 32'hffff); wr(RX_CLIP, 32'hff);
    wait_clear(RX_PEND, 0); wait_clear(RX_PEND, 1); wait_clear(TX_PEND, 0);
    settle; read_all;

    $fwrite(f, "P 0\n");
    $fclose(f);
`ifdef ARGUS_FLAGS_FAULT_W0_CLEAR
    $display("TB: FAULT_W0_CLEAR");
`elsif ARGUS_FLAGS_FAULT_RAW_SYNC
    $display("TB: FAULT_RAW_SYNC");
`elsif ARGUS_FLAGS_FAULT_XFER
    $display("TB: FAULT_XFER");
`elsif ARGUS_FLAGS_FAULT_LEN_LIVE
    $display("TB: FAULT_LEN_LIVE");
`elsif ARGUS_FLAGS_TB_SLOW
    $display("TB: nominal, fs 30.72 MSPS");
`else
    $display("TB: nominal, fs 61.44 MSPS");
`endif
    $finish;
  end

endmodule
