// ***************************************************************************
// ARGUS-93 (RnP): window, FFT and packetizer of the spectrum block, on one
// clock (sys_250m_clk in the ZCU102 design). Spec: RnP docs/spec/spectrum.md,
// sections 3.4 to 3.6.
//
//   s_* : one frame = N samples {Q[31:16], I[15:0]}, 16-bit two's complement,
//         in time order; the metadata (s_side ... s_ticks_missed) is taken
//         with the first sample of each frame.
//   ->  periodic Hann window (17-bit, 1.0 = 65536, from a quarter-wave table)
//   ->  Xilinx FFT v9.1, module argus_spectrum_xfft: radix-2 burst I/O,
//       N points, block floating point, natural order, non-real-time
//   ->  packet of 16 + N words on m_*: 8 header words, N bins
//       {Im[31:16], Re[15:0]}, 8 trailer words (spec 3.5)
//
// s_flag_ovf (sticky, from the capture) goes in header word 7 with
// fft_error. s_duration (the set's capture duration) goes in trailer word
// 3; that word waits for s_duration_valid. idle: no frame anywhere in the
// block (between a frame's first sample and the end of its packet).
//
// Drop rule (spec 3.6): a packet starts only while xfer_req is high; if it
// is low, the whole packet is read out of the core and discarded. If
// xfer_req falls during a packet, the rest of it is discarded. Either way
// packets_dropped counts it. No control register: the core's configuration
// (forward transform) is written once after reset by this module.
//
// The core is reset with the block (aresetn = ~rst), and its configuration
// is offered only outside reset. The core's configuration channel holds 16
// entries (xsim, 2026-11-29): offered on every clock of a reset longer than
// 16 clocks, it filled, s_axis_config_tready stayed low, cfg_done never rose
// and the block took no sample (the board, ARGUS-93 K1, 2026-11-29).
//
// Fault hooks for the negative controls of the xsim ladder only (never
// defined in a build): ARGUS_SPECTRUM_FAULT_NO_WINDOW (window = 1.0),
// ARGUS_SPECTRUM_FAULT_WIN_SHIFT (window index off by one sample),
// ARGUS_SPECTRUM_FAULT_BIN_OFFSET (each bin word sent one bin late),
// ARGUS_SPECTRUM_FAULT_SEQ_REPEAT (header sequence with bit 0 cleared, so
// odd sequences repeat the even ones before them),
// ARGUS_SPECTRUM_FAULT_NO_DROP_RULE (xfer_req ignored: packets wait for
// m_ready instead of being dropped), ARGUS_SPECTRUM_FAULT_CFG_IN_RESET (the
// configuration offered during reset and the core never reset, as built
// before 2026-11-29: a reset longer than 16 clocks blocks the core).
// ***************************************************************************

`timescale 1ns/100ps

module argus_spectrum_fft #(
  parameter LOG2N = 16,
  parameter WIN_FILE = "hann_q16.mem"
) (
  input             clk,
  input             rst,

  input             s_valid,
  output            s_ready,
  input      [31:0] s_data,
  input             s_side,
  input      [ 1:0] s_ch,
  input      [31:0] s_seq,
  input      [63:0] s_stamp,
  input      [31:0] s_ticks_missed,
  input             s_flag_ovf,
  input      [31:0] s_duration,
  input             s_duration_valid,

  input             xfer_req,
  output            m_valid,
  input             m_ready,
  output     [31:0] m_data,

  output reg [31:0] packets_dropped,
  output reg        fft_error,
  output            idle,
  output [32*4-1:0] dbg                // for argus_spectrum_status
);

  localparam N = 1 << LOG2N;
  localparam [7:0] VERSION = 8'd1;
  localparam [4:0] L5 = LOG2N;
  localparam [31:0] SYNC = 32'h43455053;   // "SPEC" in memory order
  localparam [31:0] SEND = 32'h444E4553;   // "SEND"

  // ---------------------------------------------------------------- config
  reg cfg_done;
  wire cfg_ready;
`ifdef ARGUS_SPECTRUM_FAULT_CFG_IN_RESET
  wire cfg_valid = ~cfg_done;
  wire core_resetn = 1'b1;
`else
  wire cfg_valid = ~cfg_done & ~rst;
  wire core_resetn = ~rst;
`endif
  always @(posedge clk) begin
    if (rst)
      cfg_done <= 1'b0;
    else if (cfg_valid & cfg_ready)
      cfg_done <= 1'b1;
  end

  // ---------------------------------------------------------- metadata FIFO
  // Two entries: a frame unloading and the next one loading. The first
  // sample of a frame waits while it is full.
  localparam MW = 1 + 2 + 32 + 64 + 32;
  reg [MW-1:0] meta_q0, meta_q1;
  reg [1:0]    meta_count;
  wire         meta_full = meta_count == 2'd2;
  wire         meta_push;
  wire         meta_pop;
  wire [MW-1:0] meta_in = {s_side, s_ch, s_seq, s_stamp, s_ticks_missed};
  assign idle = meta_count == 2'd0;

  always @(posedge clk) begin
    if (rst) begin
      meta_count <= 2'd0;
    end else begin
      case ({meta_push, meta_pop})
        2'b10: begin
          if (meta_count == 2'd0) meta_q0 <= meta_in; else meta_q1 <= meta_in;
          meta_count <= meta_count + 1'b1;
        end
        2'b01: begin
          meta_q0 <= meta_q1;
          meta_count <= meta_count - 1'b1;
        end
        2'b11: begin
          if (meta_count == 2'd1) meta_q0 <= meta_in;
          else begin meta_q0 <= meta_q1; meta_q1 <= meta_in; end
        end
        default: ;
      endcase
    end
  end

  wire        h_side  = meta_q0[MW-1];
  wire [ 1:0] h_ch    = meta_q0[MW-2 -: 2];
  wire [31:0] h_seq   = meta_q0[MW-4 -: 32];
  wire [63:0] h_stamp = meta_q0[MW-36 -: 64];
  wire [31:0] h_ticks = meta_q0[31:0];

  // ------------------------------------------------------ window pipeline
  // Five stages advancing together on ce; ce holds them while the core
  // refuses the last one.
  reg  [LOG2N-1:0] n;
  wire             ce;
  wire             fft_s_ready;
  wire             first = n == {LOG2N{1'b0}};

  assign s_ready   = ce & cfg_done & ~(first & meta_full);
  wire   accept    = s_valid & s_ready;
  assign meta_push = accept & first;

  always @(posedge clk) begin
    if (rst)
      n <= {LOG2N{1'b0}};
    else if (accept)
      n <= n + 1'b1;
  end

`ifdef ARGUS_SPECTRUM_FAULT_WIN_SHIFT
  wire [LOG2N-1:0] n_w = n + 1'b1;
`else
  wire [LOG2N-1:0] n_w = n;
`endif
  // w[n] = w[N - n]; on [0, N/2] from a table of T[m] = round(65536 (0.5 -
  // 0.5 cos(2 pi m / N))), m < N/4: T[nn] below N/4, 0.5 at N/4, and
  // 1 - T[N/2 - nn] above.
  wire [LOG2N-1:0] n_mirror = {LOG2N{1'b0}} - n_w;              // N - n, mod N
  wire [LOG2N-1:0] nn = (n_w <= N/2) ? n_w : n_mirror;
  wire [LOG2N-1:0] nn_up = N/2 - nn;
  wire [1:0]       mode = (nn < N/4) ? 2'd0 : (nn == N/4) ? 2'd1 : 2'd2;
  wire [LOG2N-3:0] addr = (nn < N/4) ? nn[LOG2N-3:0] : nn_up[LOG2N-3:0];

  reg [15:0] rom [0:N/4-1];
  initial $readmemh(WIN_FILE, rom);

  reg               v0, v1, v2, v3, v4;
  reg               l0, l1, l2, l3, l4;
  reg        [31:0] x0, x1, x2;
  reg        [ 1:0] mode0, mode1;
  reg  [LOG2N-3:0]  addr0;
  reg        [15:0] t1;
  reg        [16:0] w2;
  reg signed [33:0] pi3, pq3;
  reg        [31:0] y4;

  assign ce = ~v4 | fft_s_ready;

  always @(posedge clk) begin
    if (rst) begin
      {v0, v1, v2, v3, v4} <= 5'd0;
    end else if (ce) begin
      v0 <= accept;  v1 <= v0;  v2 <= v1;  v3 <= v2;  v4 <= v3;
    end
  end

  always @(posedge clk) begin
    if (ce) begin
      // stage 0: sample, window address
      x0 <= s_data;  l0 <= n == N-1;  mode0 <= mode;  addr0 <= addr;
      // stage 1: table read
      t1 <= rom[addr0];  x1 <= x0;  l1 <= l0;  mode1 <= mode0;
      // stage 2: window value
`ifdef ARGUS_SPECTRUM_FAULT_NO_WINDOW
      w2 <= 17'd65536;
`else
      w2 <= (mode1 == 2'd0) ? {1'b0, t1} :
            (mode1 == 2'd1) ? 17'd32768 : 17'd65536 - {1'b0, t1};
`endif
      x2 <= x1;  l2 <= l1;
      // stage 3: products (16 x 18 signed)
      pi3 <= $signed(x2[15:0])  * $signed({1'b0, w2});
      pq3 <= $signed(x2[31:16]) * $signed({1'b0, w2});
      l3 <= l2;
      // stage 4: round half up to 16 bits (|w| <= 1: no overflow)
      y4 <= {pq3[31:16] + pq3[15], pi3[31:16] + pi3[15]};
      l4 <= l3;
    end
  end

  // Rounding: (p + 2^15) >> 16 = p[31:16] + p[15], since the result fits
  // in 16 bits (|x| <= 32768, w <= 65536).

  // ------------------------------------------------------------- the core
  wire [31:0] f_data;
  wire [ 7:0] f_user;
  wire        f_valid, f_last;
  reg         f_ready;
  wire        ev_unexpected, ev_missing;
  wire [ 7:0] f_status;                // BLK_EXP in [4:0]; read by the bench
  wire        f_status_valid;

  argus_spectrum_xfft i_xfft (
    .aclk                       (clk),
    .aresetn                    (core_resetn),
    .s_axis_config_tdata        (8'h01),        // FWD_INV = 1: forward
    .s_axis_config_tvalid       (cfg_valid),
    .s_axis_config_tready       (cfg_ready),
    .s_axis_data_tdata          (y4),
    .s_axis_data_tvalid         (v4),
    .s_axis_data_tready         (fft_s_ready),
    .s_axis_data_tlast          (l4),
    .m_axis_data_tdata          (f_data),
    .m_axis_data_tuser          (f_user),
    .m_axis_data_tvalid         (f_valid),
    .m_axis_data_tready         (f_ready),
    .m_axis_data_tlast          (f_last),
    .m_axis_status_tdata        (f_status),
    .m_axis_status_tvalid       (f_status_valid),
    .m_axis_status_tready       (1'b1),
    .event_frame_started        (),
    .event_tlast_unexpected     (ev_unexpected),
    .event_tlast_missing        (ev_missing),
    .event_status_channel_halt  (),
    .event_data_in_channel_halt (),
    .event_data_out_channel_halt());

  // ----------------------------------------------------------- packetizer
  localparam [2:0] S_IDLE = 3'd0, S_HDR = 3'd1, S_BIN = 3'd2, S_TRL = 3'd3, S_DROP = 3'd4;
  reg  [2:0]  state;
  reg  [2:0]  k;
  reg  [4:0]  blk_exp;
  reg         exp_seen;
  reg  [31:0] dropped_at_start;
  reg  [31:0] p_data;
  reg         p_valid;

  wire f_beat = f_valid & f_ready;
`ifdef ARGUS_SPECTRUM_FAULT_NO_DROP_RULE
  wire xr = 1'b1;
`else
  wire xr = xfer_req;
`endif
  wire dur_ok = k != 3'd3 || s_duration_valid;   // trailer word 3 waits
`ifdef ARGUS_SPECTRUM_FAULT_BIN_OFFSET
  reg [31:0] f_prev = 32'd0;
  always @(posedge clk) if (f_beat) f_prev <= f_data;
`endif
  assign meta_pop = (state == S_TRL && (!xr || (m_ready && k == 3'd7))) ||
                    (state == S_DROP && f_beat && f_last);

  always @(*) begin
    p_valid = 1'b0;
    p_data  = 32'd0;
    f_ready = 1'b0;
    case (state)
      S_HDR: begin
        p_valid = xr;
        case (k)
          3'd0: p_data = SYNC;
          3'd1: p_data = {16'd0, L5, h_ch, h_side, VERSION};
`ifdef ARGUS_SPECTRUM_FAULT_SEQ_REPEAT
          3'd2: p_data = {h_seq[31:1], 1'b0};
`else
          3'd2: p_data = h_seq;
`endif
          3'd3: p_data = dropped_at_start;
          3'd4: p_data = h_stamp[31:0];
          3'd5: p_data = h_stamp[63:32];
          3'd6: p_data = h_ticks;
          3'd7: p_data = {30'd0, s_flag_ovf, fft_error};
          default: p_data = 32'd0;
        endcase
      end
      S_BIN: begin
        p_valid = f_valid & xr;
`ifdef ARGUS_SPECTRUM_FAULT_BIN_OFFSET
        p_data  = f_prev;
`else
        p_data  = f_data;
`endif
        f_ready = m_ready & xr;
      end
      S_TRL: begin
        p_valid = xr & dur_ok;
        case (k)
          3'd0: p_data = SEND;
          3'd1: p_data = {27'd0, blk_exp};
          3'd2: p_data = h_seq;
          3'd3: p_data = s_duration;
          default: p_data = 32'd0;
        endcase
      end
      S_DROP: f_ready = 1'b1;
      default: ;
    endcase
  end

  assign m_valid = p_valid;
  assign m_data  = p_data;

  always @(posedge clk) begin
    if (rst) begin
      state <= S_IDLE;
      k <= 3'd0;
      packets_dropped <= 32'd0;
      exp_seen <= 1'b0;
      fft_error <= 1'b0;
    end else begin
      if (ev_unexpected | ev_missing)
        fft_error <= 1'b1;
      if (f_beat) begin
        if (!exp_seen) blk_exp <= f_user[4:0];
        else if (f_user[4:0] != blk_exp) fft_error <= 1'b1;   // one exponent per frame
        exp_seen <= ~f_last;
      end
      case (state)
        S_IDLE: begin
          k <= 3'd0;
          if (f_valid && meta_count != 2'd0) begin
            dropped_at_start <= packets_dropped;
            if (xr) begin
              state <= S_HDR;
            end else begin
              state <= S_DROP;
              packets_dropped <= packets_dropped + 1'b1;
            end
          end
        end
        S_HDR: begin
          if (!xr) begin
            state <= S_DROP;
            packets_dropped <= packets_dropped + 1'b1;
          end else if (m_ready) begin
            k <= k + 1'b1;
            if (k == 3'd7) state <= S_BIN;
          end
        end
        S_BIN: begin
          if (!xr) begin
            state <= S_DROP;
            packets_dropped <= packets_dropped + 1'b1;
          end else if (f_beat && f_last) begin
            state <= S_TRL;
            k <= 3'd0;
          end
        end
        S_TRL: begin
          if (!xr) begin
            state <= S_IDLE;
            packets_dropped <= packets_dropped + 1'b1;
          end else if (m_ready && dur_ok) begin
            k <= k + 1'b1;
            if (k == 3'd7) state <= S_IDLE;
          end
        end
        S_DROP: begin
          if (f_beat && f_last) state <= S_IDLE;
        end
        default: state <= S_IDLE;
      endcase
    end
  end

  // status: state, packets sent whole, frames into and out of the core
  reg [31:0] n_sent, n_in, n_out;
  always @(posedge clk) begin
    if (rst) begin
      n_sent <= 32'd0;
      n_in <= 32'd0;
      n_out <= 32'd0;
    end else begin
      if (state == S_TRL && xr && m_ready && dur_ok && k == 3'd7) n_sent <= n_sent + 1'b1;
      if (meta_push) n_in <= n_in + 1'b1;
      if (f_beat && f_last) n_out <= n_out + 1'b1;
    end
  end
  assign dbg = {n_out, n_in, n_sent,
                {20'd0, k, exp_seen, fft_s_ready, f_valid, cfg_done, meta_count, state}};

endmodule
