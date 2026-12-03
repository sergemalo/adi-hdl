`timescale 1ns/1ps
// rx_shift_clip -- RnP RX chain, after util_wfifo and before IQO (ARGUS-116;
// RnP FPGA architecture, sections 2 and 5).
//
// Shift: dout = {din[11:0], 4'b0000} on each of the 8 lanes (I and Q of CH0
// to CH3). It takes the ADC's 12 bits and never reads [15:12], so it does
// not depend on axi_ad9361's sign-extension setting. Pure wiring: no
// register, no latency, so valid and every block after it keep CRPA's timing.
//
// Clip: a lane is clipped when its 12-bit two's-complement value is +2047
// (0x7ff) or -2048 (0x800), the ADC's rails. Counted only on a valid beat
// (util_wfifo's dout_valid_0..7 are one register). Per lane: a sticky flag
// and a 32-bit count that saturates at 2^32 - 1 (Serge, 2026-12-03; a lane
// pinned at a rail reaches 2^32 in 70 s at 61.44 MSPS).
//
// clear: a one-clock pulse in clk's domain; it zeroes every flag and count.
// A clip on the clear beat is not counted (Serge, 2026-12-03: no false
// positive from before the window). The crossing from the AXI clock is
// argus_flags' job (architecture section 4).
//
// The detection sits beside the data path, registered; flags and counts are
// registers in clk's domain, for argus_flags to carry across.
//
// Fault variants, for the bench's negative controls only:
//   RX_SHIFT_CLIP_FAULT_SIGN15     the output takes its sign from din[15]
//   RX_SHIFT_CLIP_FAULT_WORD_CLIP  the clip compare reads the 16-bit word
//   RX_SHIFT_CLIP_FAULT_THR_POS    +2046 counts as a clip
//   RX_SHIFT_CLIP_FAULT_THR_NEG    -2047 counts as a clip
//   RX_SHIFT_CLIP_FAULT_WRAP       the count wraps instead of saturating
//   RX_SHIFT_CLIP_FAULT_CLEAR_RACE a clip on the clear beat counts

module rx_shift_clip (
  input  wire        clk,       // divclk
  input  wire        valid,     // util_wfifo dout_valid_0
  input  wire        clear,     // one-clock pulse, clk's domain

  // as util_wfifo's dout_data_0..7 and iq_override's din_0..7
  input  wire [15:0] din_0, din_1, din_2, din_3, din_4, din_5, din_6, din_7,
  output wire [15:0] dout_0, dout_1, dout_2, dout_3, dout_4, dout_5, dout_6, dout_7,

  output wire [7:0]     clip_flag,        // lane k = bit k
  output wire [8*32-1:0] clip_count_flat  // lane k = bits [32k+31:32k]
);

  wire [8*16-1:0] din_flat = {din_7, din_6, din_5, din_4, din_3, din_2, din_1, din_0};
  wire [8*16-1:0] dout_flat;
  assign {dout_7, dout_6, dout_5, dout_4, dout_3, dout_2, dout_1, dout_0} = dout_flat;

  genvar g;
  generate
    for (g = 0; g < 8; g = g + 1) begin: g_lane
      wire [15:0] din = din_flat[16*g +: 16];
      wire [11:0] adc = din[11:0];

`ifdef RX_SHIFT_CLIP_FAULT_SIGN15
      assign dout_flat[16*g +: 16] = {din[15], adc[10:0], 4'b0000};
`else
      assign dout_flat[16*g +: 16] = {adc, 4'b0000};
`endif

`ifdef RX_SHIFT_CLIP_FAULT_WORD_CLIP
      wire rail = (din == 16'h07ff) || (din == 16'hf800);
`elsif RX_SHIFT_CLIP_FAULT_THR_POS
      wire rail = (adc == 12'h7ff) || (adc == 12'h7fe) || (adc == 12'h800);
`elsif RX_SHIFT_CLIP_FAULT_THR_NEG
      wire rail = (adc == 12'h7ff) || (adc == 12'h800) || (adc == 12'h801);
`else
      wire rail = (adc == 12'h7ff) || (adc == 12'h800);
`endif

      reg        flag  = 1'b0;
      reg [31:0] count = 32'd0;

      always @(posedge clk) begin
`ifdef RX_SHIFT_CLIP_FAULT_CLEAR_RACE
        if (clear) begin
          flag  <= valid & rail;
          count <= {31'd0, valid & rail};
        end else
`else
        if (clear) begin
          flag  <= 1'b0;
          count <= 32'd0;
        end else
`endif
        if (valid && rail) begin
          flag <= 1'b1;
`ifdef RX_SHIFT_CLIP_FAULT_WRAP
          count <= count + 32'd1;
`else
          if (count != 32'hffffffff) count <= count + 32'd1;
`endif
        end
      end

      assign clip_flag[g]                = flag;
      assign clip_count_flat[32*g +: 32] = count;
    end
  endgenerate

endmodule
