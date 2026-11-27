// ARGUS-93 xsim bench for argus_spectrum (rungs S3 and S5): capture, timer,
// sequencer and FFT block together. It only drives and records;
// top_sim.py checks.
//
// Defines (xvlog -d): LOG2N; LCLK_PS (l_clk period in ps, 4 / fs in 2R2T);
// OFFB (chip B's valid, 0 to 3 l_clk after chip A's); TICK_CYCLES; TICKS
// (the run lasts TICKS + 1 timer periods, minus 10 clocks: TICKS ticks);
// M (samples per lane in lanes.hex); WIN_FILE. STALL: the DMA takes nothing
// from 1.0 to 3.5 timer periods. CLK_STOP: l_clk stops from 1.0 timer
// periods + 2000 clocks, for 1.5 periods.
//
// Each core's valid is one l_clk in 4 (KB, "HDL clocks"), chip A's at phase
// 0 and chip B's at phase OFFB. A lane carries its next sample from
// lanes.hex while its core's valid is high, and garbage otherwise. lanes.hex
// holds 8 x M words {Q[31:16], I[15:0]} as on the bus: RX lanes
// (CH0..CH3) then TX lanes. Written: out.hex (packet words), win.hex (the
// FFT core's input), pend.txt (the clock of each packet's last word).
`timescale 1ns/1ps

module tb_argus_spectrum;

`ifndef LOG2N
  `define LOG2N 10
`endif
`ifndef OFFB
  `define OFFB 0
`endif
  localparam LOG2N = `LOG2N;
  localparam N = 1 << LOG2N;
  localparam PW = N + 16;
  localparam M = `M;
  localparam [1:0] OFFB = `OFFB;
  localparam TICK = `TICK_CYCLES;

  reg clk = 1'b0;
  always #2 clk = ~clk;                  // 250 MHz
  reg rst = 1'b1;
  // Everything that drives the DUT comes from registers updated with
  // non-blocking assignments, so the DUT and the recorder see one value.
  reg [31:0] cycles = 32'd0;
  always @(posedge clk) cycles <= cycles + 1;

  // ---------------------------------------------------------------- l_clk
  reg lclk = 1'b0;
  reg stopped = 1'b0;
  initial forever begin
    #(`LCLK_PS / 2000.0);
    if (!stopped) lclk = ~lclk;
  end

  reg [31:0] mem [0:8*M-1];
  initial $readmemh("lanes.hex", mem);

  reg        go = 1'b0;                  // valids start at clock 300
  reg  [1:0] ph = 2'd0;
  integer    ga_rx = 0, gb_rx = 0, ga_tx = 0, gb_tx = 0;
  reg [31:0] junk = 32'h1357_9BDF;
  wire       va = go && ph == 2'd0;
  wire       vb = go && ph == OFFB;
  always @(posedge lclk) begin
    junk <= {junk[30:0], junk[31] ^ junk[21] ^ junk[1] ^ junk[0]};
    if (go) ph <= ph + 1'b1;
    if (va) begin ga_rx <= ga_rx + 1; ga_tx <= ga_tx + 1; end
    if (vb) begin gb_rx <= gb_rx + 1; gb_tx <= gb_tx + 1; end
  end
  function [31:0] lane(input integer l, input integer g);
    lane = mem[l * M + (g < M ? g : M - 1)];
  endfunction
  wire [31:0] rx0 = va ? lane(0, ga_rx) : junk, rx1 = va ? lane(1, ga_rx) : ~junk;
  wire [31:0] rx2 = vb ? lane(2, gb_rx) : junk, rx3 = vb ? lane(3, gb_rx) : ~junk;
  wire [31:0] tx0 = va ? lane(4, ga_tx) : junk, tx1 = va ? lane(5, ga_tx) : ~junk;
  wire [31:0] tx2 = vb ? lane(6, gb_tx) : junk, tx3 = vb ? lane(7, gb_tx) : ~junk;

  // ------------------------------------------------------------------ DUT
  reg m_ready = 1'b1;
  always @(posedge clk) begin
`ifdef STALL
    m_ready <= !(cycles + 1 >= TICK && cycles + 1 < TICK * 7 / 2);
`endif
    if (cycles + 1 == 300) go <= 1'b1;
`ifdef CLK_STOP
    if (cycles + 1 == TICK + 2000) stopped <= 1'b1;
    if (cycles + 1 == TICK + 2000 + TICK * 3 / 2) stopped <= 1'b0;
`endif
  end
  wire        m_valid;
  wire [31:0] m_data;
  wire [31:0] packets_dropped, ticks_missed;
  wire        fft_error;

  argus_spectrum #(.LOG2N(LOG2N), .TICK_CYCLES(TICK), .WIN_FILE(`WIN_FILE)) dut (
    .clk(clk), .rst(rst), .l_clk(lclk),
    .adc_valid_a(va), .adc_data_a_i0(rx0[15:0]), .adc_data_a_q0(rx0[31:16]),
    .adc_data_a_i1(rx1[15:0]), .adc_data_a_q1(rx1[31:16]),
    .adc_valid_b(vb), .adc_data_b_i0(rx2[15:0]), .adc_data_b_q0(rx2[31:16]),
    .adc_data_b_i1(rx3[15:0]), .adc_data_b_q1(rx3[31:16]),
    .dac_valid_a(va), .dac_data_a_i0(tx0[15:0]), .dac_data_a_q0(tx0[31:16]),
    .dac_data_a_i1(tx1[15:0]), .dac_data_a_q1(tx1[31:16]),
    .dac_valid_b(vb), .dac_data_b_i0(tx2[15:0]), .dac_data_b_q0(tx2[31:16]),
    .dac_data_b_i1(tx3[15:0]), .dac_data_b_q1(tx3[31:16]),
    .xfer_req(1'b1), .m_axis_valid(m_valid), .m_axis_ready(m_ready), .m_axis_data(m_data),
    .packets_dropped(packets_dropped), .fft_error(fft_error), .ticks_missed(ticks_missed));

  // --------------------------------------------------------------- record
  integer fo, fw, fp, words = 0;
  initial begin
    fo = $fopen("out.hex", "w");
    fw = $fopen("win.hex", "w");
    fp = $fopen("pend.txt", "w");
  end
  always @(posedge clk) begin
    if (m_valid && m_ready) begin
      $fdisplay(fo, "%08x", m_data);
      words = words + 1;
      if (words % PW == 0) $fdisplay(fp, "%0d", cycles);
    end
    if (dut.i_fft.v4 && dut.i_fft.fft_s_ready) $fdisplay(fw, "%08x", dut.i_fft.y4);
  end

  initial begin
    repeat (10) @(posedge clk);
    rst <= 1'b0;
    wait (cycles >= (`TICKS + 1) * TICK - 10);
    @(posedge clk);
    $fclose(fo); $fclose(fw); $fclose(fp);
    $display("TB: %0d words out, %0d cycles, ticks_missed %0d, packets_dropped %0d, fft_error %0d",
             words, cycles, ticks_missed, packets_dropped, fft_error);
    $display("TB: done");
    $finish;
  end

endmodule
