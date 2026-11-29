// ***************************************************************************
// ARGUS-93 (RnP): the spectrum block. Spec: RnP docs/spec/spectrum.md,
// section 3.
//
//   argus_spectrum_capture  (l_clk -> clk): one set, 4 channels
//   timer and set sequencer (clk)
//   argus_spectrum_fft      (clk): window, FFT, packets to the DMA
//
// Every TICK_CYCLES clocks (25,000,000 = 100 ms at 250 MHz), a tick starts
// an RX set, then a TX set. A tick while the sequencer is busy is skipped
// and counted (ticks_missed, in every header).
//
// A set: wait until the FFT block is idle (spec 3.2: CH0 has no buffer);
// start the capture; take the stamp; feed CH0 from its FIFO as it comes;
// when the capture's done event arrives, the capture duration (clocks from
// start to done) is latched for the trailers; then feed CH1 to CH3 from the
// buffer. The buffer is read every clock (three stages) into an 8-entry
// skid FIFO, a read being issued only when the FIFO has room for it and the
// reads in flight: the FFT block's ready drives only that FIFO, not the
// buffer's 128 block RAMs. If CH0's FIFO overflowed, CH0 is padded with zeros to N samples
// once the done event is DONE_GUARD clocks old and the FIFO is empty (the
// FIFO's write-to-read latency is a few clocks), so the set completes; the
// overflow flag marks it.
//
// Samples: 12-bit I and Q, shifted << 4 to 16 bits into the FFT.
//
// Status (argus_spectrum_status, spec 3.7): read-only AXI-Lite, words
// 0x10 + i (clk side) and 0x20 + i (l_clk side), listed at the end of this
// file. Nothing in the block is writable.
//
// Fault hook for the negative controls of the xsim ladder only (never
// defined in a build): ARGUS_SPECTRUM_FAULT_CH0_STALL (CH0's FIFO not read
// before the done event: it overflows when N > 512).
// ***************************************************************************

`timescale 1ns/100ps

module argus_spectrum #(
  parameter LOG2N = 16,
  parameter TICK_CYCLES = 25000000,
  parameter WIN_FILE = "hann_q16.mem"
) (
  input             clk,
  input             rst,

  input             l_clk,
  input             adc_valid_a,
  input      [15:0] adc_data_a_i0, adc_data_a_q0, adc_data_a_i1, adc_data_a_q1,
  input             adc_valid_b,
  input      [15:0] adc_data_b_i0, adc_data_b_q0, adc_data_b_i1, adc_data_b_q1,
  input             dac_valid_a,
  input      [15:0] dac_data_a_i0, dac_data_a_q0, dac_data_a_i1, dac_data_a_q1,
  input             dac_valid_b,
  input      [15:0] dac_data_b_i0, dac_data_b_q0, dac_data_b_i1, dac_data_b_q1,

  input             xfer_req,
  output            m_axis_valid,
  input             m_axis_ready,
  output     [31:0] m_axis_data,

  output     [31:0] packets_dropped,
  output            fft_error,
  output reg [31:0] ticks_missed,

  input             s_axi_aclk,
  input             s_axi_aresetn,
  input             s_axi_awvalid,
  input      [15:0] s_axi_awaddr,
  input      [ 2:0] s_axi_awprot,
  output            s_axi_awready,
  input             s_axi_wvalid,
  input      [31:0] s_axi_wdata,
  input      [ 3:0] s_axi_wstrb,
  output            s_axi_wready,
  output            s_axi_bvalid,
  output     [ 1:0] s_axi_bresp,
  input             s_axi_bready,
  input             s_axi_arvalid,
  input      [15:0] s_axi_araddr,
  input      [ 2:0] s_axi_arprot,
  output            s_axi_arready,
  output            s_axi_rvalid,
  output     [ 1:0] s_axi_rresp,
  output     [31:0] s_axi_rdata,
  input             s_axi_rready
);

  localparam N = 1 << LOG2N;
  localparam DONE_GUARD = 63;

  // ------------------------------------------------------------- capture
  reg         start_rx, start_tx;
  wire        done;
  wire        ch0_valid, stamp_valid, ovf;
  wire        ch0_ready;
  reg         stamp_ready;
  wire [23:0] ch0_data;
  wire [63:0] stamp_data;
  reg  [LOG2N:0] raddr;
  wire [71:0] rd_data;
  wire [32*9-1:0] dbg_l;
  wire [32*4-1:0] dbg_fft;

  argus_spectrum_capture #(.LOG2N(LOG2N)) i_capture (
    .l_clk(l_clk),
    .adc_valid_a(adc_valid_a), .adc_data_a_i0(adc_data_a_i0), .adc_data_a_q0(adc_data_a_q0),
    .adc_data_a_i1(adc_data_a_i1), .adc_data_a_q1(adc_data_a_q1),
    .adc_valid_b(adc_valid_b), .adc_data_b_i0(adc_data_b_i0), .adc_data_b_q0(adc_data_b_q0),
    .adc_data_b_i1(adc_data_b_i1), .adc_data_b_q1(adc_data_b_q1),
    .dac_valid_a(dac_valid_a), .dac_data_a_i0(dac_data_a_i0), .dac_data_a_q0(dac_data_a_q0),
    .dac_data_a_i1(dac_data_a_i1), .dac_data_a_q1(dac_data_a_q1),
    .dac_valid_b(dac_valid_b), .dac_data_b_i0(dac_data_b_i0), .dac_data_b_q0(dac_data_b_q0),
    .dac_data_b_i1(dac_data_b_i1), .dac_data_b_q1(dac_data_b_q1),
    .clk(clk), .rst(rst),
    .start_rx(start_rx), .start_tx(start_tx), .done(done),
    .ch0_valid(ch0_valid), .ch0_ready(ch0_ready), .ch0_data(ch0_data),
    .stamp_valid(stamp_valid), .stamp_ready(stamp_ready), .stamp_data(stamp_data),
    .rd_addr(raddr[LOG2N-1:0]), .rd_data(rd_data),
    .ovf(ovf), .dbg_l(dbg_l));

  // --------------------------------------------------------------- timer
  reg [31:0] tcnt;
  reg        tick;
  always @(posedge clk) begin
    if (rst) begin
      tcnt <= 32'd0;
      tick <= 1'b0;
    end else begin
      tick <= tcnt == TICK_CYCLES - 1;
      tcnt <= (tcnt == TICK_CYCLES - 1) ? 32'd0 : tcnt + 1'b1;
    end
  end

  // ----------------------------------------------------------- sequencer
  localparam [2:0] Q_WAIT = 3'd0, Q_START = 3'd1, Q_STAMP = 3'd2, Q_CH0 = 3'd3, Q_BUF = 3'd4;
  reg  [2:0]  q;
  reg         side;
  reg  [1:0]  ch;
  reg  [31:0] seq_rx, seq_tx;
  reg  [63:0] stamp;
  reg  [LOG2N:0] cnt;                  // samples of this channel taken by the FFT block
  reg  [31:0] dur_cnt, duration;
  reg         dur_run, dur_valid, done_seen;
  reg  [5:0]  guard;

  wire        fft_idle;
  wire        f_ready;
  wire        f_valid;
  wire [31:0] f_data;
  wire        take = f_valid & f_ready;
  wire        last = cnt == N - 1;

  // CH0: from its FIFO, or zeros once the capture is over and the FIFO empty
  wire        pad = done_seen && guard == DONE_GUARD && !ch0_valid;
`ifdef ARGUS_SPECTRUM_FAULT_CH0_STALL
  wire        ch0_open = done_seen;
`else
  wire        ch0_open = 1'b1;
`endif
  wire        c0_valid = (q == Q_CH0) && ((ch0_valid && ch0_open) || pad);
  assign      ch0_ready = (q == Q_CH0) && ch0_open && f_ready;
  wire [23:0] c0_data = ch0_valid ? ch0_data : 24'd0;

  // CH1 to CH3: three read stages from the buffer, then the skid FIFO
  reg         b1, b2, b3;              // reads in flight
  reg  [3:0]  sk_level;
  reg  [2:0]  sk_wr, sk_rd;
  reg  [23:0] sk_mem [0:7];
  wire        issue = (q == Q_BUF) && done_seen && raddr != N &&
                      sk_level + b1 + b2 + b3 < 4'd8;
  wire [23:0] rd_ch = ch == 2'd1 ? rd_data[23:0] : ch == 2'd2 ? rd_data[47:24] : rd_data[71:48];
  wire        sk_pop = (q == Q_BUF) && take;

  wire [23:0] w = (q == Q_CH0) ? c0_data : sk_mem[sk_rd];
  assign f_valid = c0_valid || (q == Q_BUF && sk_level != 4'd0);
  assign f_data = {w[23:12], 4'd0, w[11:0], 4'd0};

  always @(posedge clk) begin
    start_rx <= 1'b0;
    start_tx <= 1'b0;
    stamp_ready <= 1'b0;
    if (rst) begin
      q <= Q_WAIT;
      side <= 1'b0;
      ch <= 2'd0;
      seq_rx <= 32'd0;
      seq_tx <= 32'd0;
      ticks_missed <= 32'd0;
      cnt <= 'd0;
      raddr <= 'd0;
      b1 <= 1'b0;
      b2 <= 1'b0;
      b3 <= 1'b0;
      sk_level <= 4'd0;
      sk_wr <= 3'd0;
      sk_rd <= 3'd0;
      dur_run <= 1'b0;
      dur_valid <= 1'b0;
      done_seen <= 1'b0;
      duration <= 32'd0;
      dur_cnt <= 32'd0;
      guard <= 6'd0;
    end else begin
      if (tick) begin
        if (q == Q_WAIT) begin
          side <= 1'b0;
          q <= Q_START;
        end else
          ticks_missed <= ticks_missed + 1'b1;
      end

      // capture duration
      if (dur_run && dur_cnt != 32'hFFFF_FFFF)
        dur_cnt <= dur_cnt + 1'b1;
      if (done) begin
        done_seen <= 1'b1;
        dur_run <= 1'b0;
        dur_valid <= 1'b1;
        duration <= dur_cnt;
      end
      if (done_seen && guard != DONE_GUARD)
        guard <= guard + 1'b1;

      // buffer read stages and the skid FIFO
      b1 <= issue;
      b2 <= b1;
      b3 <= b2;
      if (issue) raddr <= raddr + 1'b1;
      if (b3) begin
        sk_mem[sk_wr] <= rd_ch;
        sk_wr <= sk_wr + 1'b1;
      end
      if (sk_pop) sk_rd <= sk_rd + 1'b1;
      sk_level <= sk_level + b3 - sk_pop;

      case (q)
        Q_START: if (fft_idle) begin
          if (side) start_tx <= 1'b1; else start_rx <= 1'b1;
          dur_cnt <= 32'd0;
          dur_run <= 1'b1;
          dur_valid <= 1'b0;
          done_seen <= 1'b0;
          guard <= 6'd0;
          q <= Q_STAMP;
        end
        Q_STAMP: if (stamp_valid && !stamp_ready) begin
          stamp <= stamp_data;
          stamp_ready <= 1'b1;
          ch <= 2'd0;
          cnt <= 'd0;
          q <= Q_CH0;
        end
        Q_CH0: if (take) begin
          cnt <= last ? 'd0 : cnt + 1'b1;
          if (last) begin
            ch <= 2'd1;
            raddr <= 'd0;
            q <= Q_BUF;
          end
        end
        Q_BUF: if (take) begin
          cnt <= last ? 'd0 : cnt + 1'b1;
          if (last) begin             // every read issued is taken: all empty
            raddr <= 'd0;
            if (ch != 2'd3)
              ch <= ch + 1'b1;
            else begin
              if (side) seq_tx <= seq_tx + 1'b1; else seq_rx <= seq_rx + 1'b1;
              if (side)
                q <= Q_WAIT;
              else begin
                side <= 1'b1;
                q <= Q_START;
              end
            end
          end
        end
        default: ;
      endcase
    end
  end

  // ----------------------------------------------------------------- FFT
  argus_spectrum_fft #(.LOG2N(LOG2N), .WIN_FILE(WIN_FILE)) i_fft (
    .clk(clk), .rst(rst),
    .s_valid(f_valid), .s_ready(f_ready), .s_data(f_data),
    .s_side(side), .s_ch(ch), .s_seq(side ? seq_tx : seq_rx), .s_stamp(stamp),
    .s_ticks_missed(ticks_missed),
    .s_flag_ovf(ovf), .s_duration(duration), .s_duration_valid(dur_valid),
    .xfer_req(xfer_req), .m_valid(m_axis_valid), .m_ready(m_axis_ready), .m_data(m_axis_data),
    .packets_dropped(packets_dropped), .fft_error(fft_error), .idle(fft_idle),
    .dbg(dbg_fft));

  // -------------------------------------------------------------- status
  // clk side, word 0x10 + i:
  //   0  state: [2:0] sequencer, [3] side, [5:4] channel, [6] done_seen,
  //      [7] dur_valid, [11:8] skid level, [12] xfer_req, [13] m_axis_valid,
  //      [14] m_axis_ready, [15] ch0_valid, [16] stamp_valid, [17] FFT block
  //      ready, [18] FFT block valid, [19] fft_idle, [20] fft_error, [21] ovf,
  //      [22] rst, [29:24] guard
  //   1  FFT block: [2:0] packetizer, [4:3] meta_count, [5] cfg_done,
  //      [6] core out valid, [7] core in ready, [8] exp_seen, [11:9] k
  //   2  clk cycles  3 ticks  4 ticks_missed  5 starts issued
  //   6  done events received  7 seq_rx  8 seq_tx  9 packets_dropped
  //   10 packets sent whole  11 frames into the core  12 frames out of it
  //   13 samples of this channel taken (cnt)  14 buffer read address
  // l_clk side, word 0x20 + i:
  //   0  [0] armed, [1] active, [2] side, [3] ovf, [4] reset, [5] CH0 FIFO
  //      ready, [22:6] write count
  //   1  l_clk cycles  2 RX strobes (chip A)  3 TX strobes (chip A)
  //   4  chip B RX valids  5 chip B TX valids  6 start events received
  //   7  done events issued  8 captures begun
  // Counters wrap at 2^32. The l_clk side's are never reset.
  reg [31:0] n_clk, n_ticks, n_starts, n_dones;
  always @(posedge clk) begin
    n_clk <= n_clk + 1'b1;
    if (rst) begin
      n_ticks <= 32'd0;
      n_starts <= 32'd0;
      n_dones <= 32'd0;
    end else begin
      if (tick) n_ticks <= n_ticks + 1'b1;
      if (start_rx | start_tx) n_starts <= n_starts + 1'b1;
      if (done) n_dones <= n_dones + 1'b1;
    end
  end
  initial n_clk = 32'd0;

  wire [31:0] c_state = {2'd0, guard, 1'b0, rst, ovf, fft_error, fft_idle, f_valid, f_ready,
                         stamp_valid, ch0_valid, m_axis_ready, m_axis_valid, xfer_req,
                         sk_level, dur_valid, done_seen, ch, side, q};
  wire [16:0] cnt17 = cnt, raddr17 = raddr;
  wire [32*15-1:0] st_clk = {{15'd0, raddr17}, {15'd0, cnt17}, dbg_fft[127:96], dbg_fft[95:64],
                             dbg_fft[63:32], packets_dropped, seq_tx, seq_rx, n_dones, n_starts,
                             ticks_missed, n_ticks, n_clk, dbg_fft[31:0], c_state};

  argus_spectrum_status #(.CLK_WORDS(15), .L_WORDS(9)) i_status (
    .clk(clk), .st_clk(st_clk), .l_clk(l_clk), .st_l(dbg_l),
    .s_axi_aclk(s_axi_aclk), .s_axi_aresetn(s_axi_aresetn),
    .s_axi_awvalid(s_axi_awvalid), .s_axi_awaddr(s_axi_awaddr), .s_axi_awprot(s_axi_awprot),
    .s_axi_awready(s_axi_awready), .s_axi_wvalid(s_axi_wvalid), .s_axi_wdata(s_axi_wdata),
    .s_axi_wstrb(s_axi_wstrb), .s_axi_wready(s_axi_wready), .s_axi_bvalid(s_axi_bvalid),
    .s_axi_bresp(s_axi_bresp), .s_axi_bready(s_axi_bready), .s_axi_arvalid(s_axi_arvalid),
    .s_axi_araddr(s_axi_araddr), .s_axi_arprot(s_axi_arprot), .s_axi_arready(s_axi_arready),
    .s_axi_rvalid(s_axi_rvalid), .s_axi_rresp(s_axi_rresp), .s_axi_rdata(s_axi_rdata),
    .s_axi_rready(s_axi_rready));

endmodule
