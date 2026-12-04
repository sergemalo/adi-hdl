`timescale 1ns/1ps
// tx_pattern_check -- RnP's TX pattern checker (ARGUS-119; RnP FPGA
// architecture, section 8). It reads util_rfifo's outputs in l_clk and
// checks the counter pattern of RnP docs/spec/tx-pattern.md:
//
//   file channel c, frame n:  I = (n + c*0x4000) mod 2^16,  Q = I ^ K[c]
//   K = 0xA5A1, 0xA5A2, 0xA5A3, 0xA5A4
//
// TX channel k is lanes 2k (I) and 2k+1 (Q). Chip A's channels (0, 1) take a
// sample on valid_a (dout_valid_out_0), chip B's (2, 3) on valid_b
// (dout_valid_out_4): a strobe. A channel is read only on strobes where both
// its lanes are enabled (dout_enable, DATA_SEL = DMA).
//
// Per channel, after clear (the arm):
//   search   wait for frame 0 of some c (I = c << 14, Q = I ^ K[c])
//   confirm  the next 32 strobes must carry frames 1..32 of that c; on the
//            first that doesn't, drop the candidate (nothing counted) and
//            examine that word again as a frame 0
//   locked   on frame 32: 33 frames checked. Then each strobe expects frame
//            n = frames checked: each wrong lane word (I and Q apart) counts
//            one mismatch, no resync; the first since clear is kept
//   done     once frames checked = length: nothing more is checked
// Locks must all fall on one l_clk edge (the DAC sync aligns both chips'
// strobes); a lock on a later edge than an earlier one sets locks_differ.
//
// status, 15 words (word w = bits [32w+31:32w]), as argus_flags maps them
// from TX_CHK_STATE (0x04C):
//   0  STATE      [3:0] locked, [7:4] done, [9+2k:8+2k] channel k's c (0 until
//                 locked), [16] locks_differ, [31] a mismatch was seen
//   1  MISMATCHES wrong lane words, saturating
//   2  FIRST_LANE [2:0]
//   3,4 FIRST_FRAME lo, hi: the frame expected at the first mismatch
//   5  FIRST_EXPECTED [15:0]   6  FIRST_READ [15:0]
//   7..14 FRAMES_CH0..3 lo, hi: frames checked
// Every status bit is a register, cleared on the clock that takes clear.
//
// Timing: one pipeline stage takes the strobe and the lanes; the next
// updates the state. Strobes come every 4 l_clk (2R2T), but nothing relies
// on it. Frames left to check count down, so no 64-bit compare follows an add.
//
// Fault variants, for the D.5 bench's negative controls only:
//   TX_PATTERN_CHECK_FAULT_NO_Q          Q lanes not compared once locked
//   TX_PATTERN_CHECK_FAULT_ANY_INC       a word of the right channel ahead of
//                                        the one expected (by < 0x8000) is
//                                        accepted, and followed
//   TX_PATTERN_CHECK_FAULT_ACCEPT_REPEAT the frame before the one expected is
//                                        accepted, and the expectation held
//   TX_PATTERN_CHECK_FAULT_NO_CONFIRM    lock on frame 0 itself
//   TX_PATTERN_CHECK_FAULT_CONFIRM31     lock after frames 1..31
//   TX_PATTERN_CHECK_FAULT_NO_STOP       length ignored: never done
//   TX_PATTERN_CHECK_FAULT_NO_XCHIP      locks_differ never set

module tx_pattern_check (
  input  wire          clk,          // l_clk
  input  wire          clear,        // one clk: clear and arm (argus_flags tx_chk_clear)
  input  wire [63:0]   length,       // N, held from the arm on (argus_flags)
  input  wire          valid_a,      // util_rfifo dout_valid_out_0
  input  wire          valid_b,      // util_rfifo dout_valid_out_4
  input  wire [7:0]    enable,       // util_rfifo dout_enable_0..7
  input  wire [15:0]   data_0, data_1, data_2, data_3,
  input  wire [15:0]   data_4, data_5, data_6, data_7,
  output wire [479:0]  status
);

`ifdef TX_PATTERN_CHECK_FAULT_NO_CONFIRM
  localparam CONFIRM = 0;
`elsif TX_PATTERN_CHECK_FAULT_CONFIRM31
  localparam CONFIRM = 31;
`else
  localparam CONFIRM = 32;
`endif
  localparam [1:0] S_SEARCH = 2'd0, S_CONFIRM = 2'd1, S_LOCKED = 2'd2, S_DONE = 2'd3;

  function [15:0] key(input [1:0] c);
    case (c)
      2'd0: key = 16'hA5A1;
      2'd1: key = 16'hA5A2;
      2'd2: key = 16'hA5A3;
      default: key = 16'hA5A4;
    endcase
  endfunction

  wire [127:0] data = {data_7, data_6, data_5, data_4, data_3, data_2, data_1, data_0};

  // per channel, to the shared stage
  wire [3:0]   lock_now;          // this clock, the channel locks
  wire [7:0]   mm;                // this clock, lane l's word is wrong
  wire [63:0]  ch_frame [0:3];    // frame expected now
  wire [15:0]  ch_exp_i [0:3], ch_exp_q [0:3], ch_rd_i [0:3], ch_rd_q [0:3];
  wire [3:0]   ch_locked, ch_done;
  wire [1:0]   ch_c [0:3];
  wire [63:0]  ch_frames [0:3];

  genvar k;
  generate
  for (k = 0; k < 4; k = k + 1) begin : g_ch
    // ---- stage 1: the strobe and the lanes
    wire en = enable[2*k] & enable[2*k+1];
    wire stb = (k < 2 ? valid_a : valid_b) & en;
    reg         p_stb = 1'b0;
    reg  [15:0] p_i = 16'd0, p_q = 16'd0;
    always @(posedge clk) begin
      p_stb <= stb & ~clear;
      p_i   <= data[32*k +: 16];
      p_q   <= data[32*k+16 +: 16];
    end

    // ---- stage 2: the state
    reg  [1:0]  st = S_SEARCH;
    reg  [1:0]  c = 2'd0;
    reg  [15:0] exp_i = 16'd0;           // I of the frame expected next
    reg  [5:0]  cnt = 6'd0;              // frames confirmed after the candidate
    reg  [63:0] frames = 64'd0;          // frames checked (from the lock)
    reg  [63:0] left = 64'd0;            // frames still to check (locked)

    wire [15:0] exp_q   = exp_i ^ key(c);
    wire        f0      = p_i[13:0] == 14'd0 && p_q == (p_i ^ key(p_i[15:14]));
    wire        ok_i    = p_i == exp_i;
    wire        ok_q    = p_q == exp_q;
    wire        len_le  = length <= CONFIRM + 1;         // done at the lock
`ifdef TX_PATTERN_CHECK_FAULT_ANY_INC
    wire [15:0] ahead   = p_i - exp_i;
    wire        skip    = !(ok_i && ok_q) && p_q == (p_i ^ key(c)) && ahead < 16'h8000;
`else
    wire        skip    = 1'b0;
`endif
`ifdef TX_PATTERN_CHECK_FAULT_ACCEPT_REPEAT
    wire        repeat_ = !(ok_i && ok_q) && p_i == exp_i - 16'd1 && p_q == ((exp_i - 16'd1) ^ key(c));
`else
    wire        repeat_ = 1'b0;
`endif
    wire        chk     = p_stb && st == S_LOCKED;
`ifdef TX_PATTERN_CHECK_FAULT_NO_Q
    wire        bad_q   = 1'b0;
`else
    wire        bad_q   = !ok_q;
`endif
    assign mm[2*k]   = chk && !skip && !repeat_ && !ok_i;
    assign mm[2*k+1] = chk && !skip && !repeat_ && bad_q;

    // the confirmed count that locks: CONFIRM frames after frame 0
    wire        confirm_done = (cnt == CONFIRM - 1);
    wire        lock_c  = p_stb && st == S_CONFIRM && ok_i && ok_q && confirm_done;
`ifdef TX_PATTERN_CHECK_FAULT_NO_CONFIRM
    wire        lock_s  = p_stb && (st == S_SEARCH || st == S_CONFIRM) && f0;
`else
    wire        lock_s  = 1'b0;
`endif
    assign lock_now[k] = lock_c || lock_s;

    always @(posedge clk) begin
      if (clear) begin
        st     <= S_SEARCH;
        c      <= 2'd0;
        exp_i  <= 16'd0;
        cnt    <= 6'd0;
        frames <= 64'd0;
        left   <= 64'd0;
      end else if (p_stb) begin
        case (st)
          S_SEARCH, S_CONFIRM: begin
            if (lock_s) begin                       // NO_CONFIRM only
              c      <= p_i[15:14];
              exp_i  <= p_i + 16'd1;
              frames <= 64'd1;
              left   <= length - 64'd1;
              st     <= len_le ? S_DONE : S_LOCKED;
            end else if (st == S_CONFIRM && ok_i && ok_q) begin
              exp_i <= exp_i + 16'd1;
              if (confirm_done) begin
                frames <= CONFIRM + 1;
                left   <= length - (CONFIRM + 1);
                st     <= len_le ? S_DONE : S_LOCKED;
              end else
                cnt <= cnt + 6'd1;
            end else if (f0) begin                  // a (new) candidate
              c     <= p_i[15:14];
              exp_i <= p_i + 16'd1;
              cnt   <= 6'd0;
              st    <= S_CONFIRM;
            end else
              st <= S_SEARCH;
          end
          S_LOCKED: begin
            frames <= frames + 64'd1;
            left   <= left - 64'd1;
            if (repeat_)
              exp_i <= exp_i;
            else if (skip)
              exp_i <= p_i + 16'd1;
            else
              exp_i <= exp_i + 16'd1;
`ifndef TX_PATTERN_CHECK_FAULT_NO_STOP
            if (left == 64'd1) st <= S_DONE;
`endif
          end
          default: ;                                // done: nothing more
        endcase
      end
    end

    assign ch_frame[k]  = frames;
    assign ch_exp_i[k]  = exp_i;
    assign ch_exp_q[k]  = exp_q;
    assign ch_rd_i[k]   = p_i;
    assign ch_rd_q[k]   = p_q;
    assign ch_locked[k] = st == S_LOCKED || st == S_DONE;
    assign ch_done[k]   = st == S_DONE;
    assign ch_c[k]      = ch_locked[k] ? c : 2'd0;
    assign ch_frames[k] = frames;
  end
  endgenerate

  // ---- shared: mismatch count, the first mismatch, the lock edge
  reg  [31:0] mismatches = 32'd0;
  reg         mm_seen = 1'b0;
  reg  [2:0]  first_lane = 3'd0;
  reg  [63:0] first_frame = 64'd0;
  reg  [15:0] first_exp = 16'd0, first_rd = 16'd0;
  reg         lock_seen = 1'b0, locks_differ = 1'b0;

  wire [3:0]  n_mm = mm[0] + mm[1] + mm[2] + mm[3] + mm[4] + mm[5] + mm[6] + mm[7];
  wire [32:0] mm_sum = {1'b0, mismatches} + n_mm;

  // the lowest wrong lane this clock
  reg  [2:0]  lo_lane;
  integer     l;
  always @(*) begin
    lo_lane = 3'd0;
    for (l = 7; l >= 0; l = l - 1)
      if (mm[l]) lo_lane = l;
  end
  wire [1:0]  lo_ch = lo_lane[2:1];

  always @(posedge clk) begin
    if (clear) begin
      mismatches   <= 32'd0;
      mm_seen      <= 1'b0;
      first_lane   <= 3'd0;
      first_frame  <= 64'd0;
      first_exp    <= 16'd0;
      first_rd     <= 16'd0;
      lock_seen    <= 1'b0;
      locks_differ <= 1'b0;
    end else begin
      mismatches <= mm_sum[32] ? 32'hFFFFFFFF : mm_sum[31:0];
      if (mm != 8'd0 && !mm_seen) begin
        mm_seen     <= 1'b1;
        first_lane  <= lo_lane;
        first_frame <= ch_frame[lo_ch];
        first_exp   <= lo_lane[0] ? ch_exp_q[lo_ch] : ch_exp_i[lo_ch];
        first_rd    <= lo_lane[0] ? ch_rd_q[lo_ch]  : ch_rd_i[lo_ch];
      end
      if (lock_now != 4'd0) begin
        lock_seen <= 1'b1;
`ifndef TX_PATTERN_CHECK_FAULT_NO_XCHIP
        if (lock_seen) locks_differ <= 1'b1;
`endif
      end
    end
  end

  wire [31:0] state = {mm_seen, 14'd0, locks_differ,
                       ch_c[3], ch_c[2], ch_c[1], ch_c[0], ch_done, ch_locked};

  assign status = {ch_frames[3], ch_frames[2], ch_frames[1], ch_frames[0],
                   16'd0, first_rd, 16'd0, first_exp, first_frame,
                   29'd0, first_lane, mismatches, state};

endmodule
