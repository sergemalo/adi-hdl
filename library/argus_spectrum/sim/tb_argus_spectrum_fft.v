// ARGUS-93 xsim bench for argus_spectrum_fft (rungs S0-S2, and the drop
// rule's basics). It only drives and records; spectrum_sim.py checks.
//
// Defines (xvlog -d): LOG2N, FRAMES, GAPS (random idle input cycles),
// BACKPRESSURE (random m_ready), and the bench-side negative controls:
// FAULT_IQ_SWAP (I and Q swapped at the input), FAULT_DROP_WORD (output word
// 1000 not recorded), FAULT_PREV_EXP (each trailer's exponent replaced by
// the previous packet's). XFER (rung S4): xfer_req low for 1700 of every
// 5003 cycles; the sink takes words only while it is high. In the cwd:
// in.hex (FRAMES x N words {Q, I}) is read; out.hex (packet words),
// win.hex (the core's input: windowed samples), status.hex (the core's
// status channel) and xfer.txt (F or R, and the output word count, at each
// fall and rise of xfer_req) are written. The trailer's duration word is
// driven as 0x00D00000 + the packet's sequence number.
`timescale 1ns/100ps

module tb_argus_spectrum_fft;

`ifndef LOG2N
  `define LOG2N 10
`endif
`ifndef FRAMES
  `define FRAMES 8
`endif
  localparam LOG2N = `LOG2N;
  localparam N = 1 << LOG2N;
  localparam F = `FRAMES;
  localparam PW = N + 16;

  reg clk = 1'b0;
  always #2 clk = ~clk;                  // 250 MHz
  reg rst = 1'b1;

  reg  [31:0] mem [0:F*N-1];
  initial $readmemh("in.hex", mem);

  // 32-bit LFSRs for gaps and backpressure
  reg [31:0] lfsr_in = 32'h1234_5678, lfsr_out = 32'h8765_4321;
  always @(posedge clk) begin
    lfsr_in  <= {lfsr_in[30:0],  lfsr_in[31]  ^ lfsr_in[21]  ^ lfsr_in[1]  ^ lfsr_in[0]};
    lfsr_out <= {lfsr_out[30:0], lfsr_out[31] ^ lfsr_out[21] ^ lfsr_out[1] ^ lfsr_out[0]};
  end

  // ------------------------------------------------------------- driver
  integer     idx = 0;                   // next input sample, over all frames
  wire [31:0] f_of = idx / N;
  reg         s_valid;
  wire        s_ready;
  wire [31:0] word = mem[idx < F*N ? idx : 0];
`ifdef FAULT_IQ_SWAP
  wire [31:0] s_data = {word[15:0], word[31:16]};
`else
  wire [31:0] s_data = word;
`endif
`ifdef GAPS
  wire gap = lfsr_in[3:0] < 4'd5;        // about 1 cycle in 3 idle
`else
  wire gap = 1'b0;
`endif

  always @(*) s_valid = !rst && idx < F*N && !gap;
  always @(posedge clk) if (s_valid && s_ready) idx <= idx + 1;

  // ------------------------------------------------------------- sink
  integer cycles = 0;
  reg  [31:0] xc = 32'd0;                // xfer_req's own counter
  always @(posedge clk) xc <= xc + 1;
`ifdef XFER
  wire xfer_req = (xc % 5003) < 3303;
`else
  wire xfer_req = 1'b1;
`endif
`ifdef BACKPRESSURE
  wire bp_ok = lfsr_out[2:0] != 3'd0;    // 1 cycle in 8 refused
  wire dur_valid = lfsr_out[5:4] != 2'd0;
`else
  wire bp_ok = 1'b1;
  wire dur_valid = 1'b1;
`endif
  wire m_ready = bp_ok & xfer_req;
  wire        m_valid;
  wire [31:0] m_data;
  wire [31:0] packets_dropped;
  wire        fft_error;
  wire        idle;
  wire [31:0] h_seq_now;                 // the packet being sent

  argus_spectrum_fft #(.LOG2N(LOG2N), .WIN_FILE(`WIN_FILE)) dut (
    .clk(clk), .rst(rst),
    .s_valid(s_valid), .s_ready(s_ready), .s_data(s_data),
    .s_side(f_of[0]), .s_ch(f_of[2:1]), .s_seq(32'd100 + f_of),
    .s_stamp(64'h0000_0001_0000_0000 + f_of * 64'd458752), .s_ticks_missed(3 * f_of),
    .s_flag_ovf(1'b0), .s_duration(32'h00D0_0000 + h_seq_now), .s_duration_valid(dur_valid),
    .xfer_req(xfer_req), .m_valid(m_valid), .m_ready(m_ready), .m_data(m_data),
    .packets_dropped(packets_dropped), .fft_error(fft_error), .idle(idle));
  assign h_seq_now = dut.h_seq;

  integer fo, fw, fs, fx, words = 0, kept = 0;
  reg xfer_d = 1'b1;
  reg [31:0] prev_exp = 32'd0, this_exp, out_word;
  initial begin
    fo = $fopen("out.hex", "w");
    fw = $fopen("win.hex", "w");
    fs = $fopen("status.hex", "w");
    fx = $fopen("xfer.txt", "w");
  end

  always @(posedge clk) begin
    // the edge is logged before this cycle's word: R n = word n is the first after the rise
    if (xfer_req != xfer_d) $fdisplay(fx, "%s %0d", xfer_req ? "R" : "F", words);
    xfer_d <= xfer_req;
    if (m_valid && m_ready) begin
      out_word = m_data;
      if (words % PW == N + 9) begin     // the trailer's exponent word
        this_exp = m_data;
`ifdef FAULT_PREV_EXP
        if (words >= PW) out_word = prev_exp;
`endif
        prev_exp = this_exp;
      end
`ifdef FAULT_DROP_WORD
      if (words != 1000) begin $fdisplay(fo, "%08x", out_word); kept = kept + 1; end
`else
      $fdisplay(fo, "%08x", out_word); kept = kept + 1;
`endif
      words = words + 1;
    end
    if (dut.v4 && dut.fft_s_ready) $fdisplay(fw, "%08x", dut.y4);
    if (dut.f_status_valid) $fdisplay(fs, "%02x", dut.f_status);
  end

  initial begin
    // longer than 16 clocks, as on the board (argus_spectrum_fft.v, the configuration)
    repeat (100) @(posedge clk);
    rst = 1'b0;
    // until every frame is in and out (sent or dropped)
    while (!(idx == F * N && idle && dut.v0 == 1'b0) && cycles < F * (40 * N + 20000)) begin
      @(posedge clk);
      cycles = cycles + 1;
    end
    repeat (100) @(posedge clk);
    $fclose(fo); $fclose(fw); $fclose(fs); $fclose(fx);
    $display("TB: %0d words out (%0d recorded), %0d expected, %0d cycles, fft_error %0d, packets_dropped %0d",
             words, kept, F * PW, cycles, fft_error, packets_dropped);
    $display("TB: done");
    $finish;
  end

endmodule
