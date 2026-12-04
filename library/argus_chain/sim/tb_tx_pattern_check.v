// ARGUS-119, rung D.5: tx_pattern_check on the real TX FIFO path.
//
// As in fmcomms5_bd.tcl: a DMA model on m_axis (divclk) feeds util_upack2
// (8 lanes x 16 bits), which util_rfifo pulls from (din_clk = divclk) to feed
// the DACs (dout_clk = l_clk, one sample every 4 l_clk in 2R2T). The checker
// taps util_rfifo's outputs, as it will in the block design. Clocks and
// resets as the ARGUS-91 bench (projects/fmcomms5/zcu102/sim/tb_rfifo_ratio.v).
//
// stim.mem (tpc_sim.py gen), one command per 132-bit word {op[3:0], arg[127:0]}:
//   1 D  a beat: arg is s_axis_data; held until upack takes it
//   2 S  stall: s_axis_valid low for arg divclk (>= 1)
//   3 E  dac_enable (DATA_SEL = DMA) per lane = arg[7:0]
//   4 A  arm: one clear pulse to the checker, length = arg[63:0]
//   5 Q  stop the DMA, run arg divclk more, dump and finish
// E and A each take one divclk with s_axis_valid low.
//
// Chip B's DAC cadence (util_rfifo lanes 4-7) is chip A's delayed by
// +boff=<0..3> l_clk (default 0: aligned, as the DAC sync makes it).
//
// rec.txt, for tpc_sim.py check (t: the l_clk edge that takes the values):
//   A t length              the checker takes clear
//   V t va vb en d0 .. d7   a strobe: dout_valid_out_0, _4, dout_enable, lanes
//   Z w0 .. w14             the checker's status words at the end
//   TB: ...                 a summary line

`timescale 1ns/100ps

module tb_tx_pattern_check;

  localparam DEPTH = 1 << 17;

  integer boff = 0;

  reg l_clk = 1'b0;
  always #2 l_clk = ~l_clk;

  wire div_raw;
  reg  divclk = 1'b0;
  util_clkdiv #(.SIM_DEVICE("ULTRASCALE"), .SEL_0_DIV(4), .SEL_1_DIV(2)) i_clkdiv (
    .clk (l_clk), .clk_sel (1'b0), .clk_out (div_raw));
  always @(div_raw) divclk <= div_raw;

  reg dout_rst = 1'b1;     // axi_ad9361 rst (l_clk)
  reg div_rstn = 1'b0;     // proc_sys_reset (divclk)
  initial begin
    if (!$value$plusargs("boff=%d", boff)) boff = 0;
    #300; @(posedge l_clk) dout_rst <= 1'b0;
    #40;  @(posedge divclk) div_rstn <= 1'b1;
  end

  // DAC cadence: axi_ad9361_tx dac_valid, one every 4 l_clk; chip B delayed
  reg [1:0] cnt = 2'd0;
  reg       valid_a = 1'b0;
  reg [3:0] va_sh = 4'd0;
  always @(posedge l_clk) begin
    if (dout_rst) begin
      cnt <= 2'd0;
      valid_a <= 1'b0;
    end else begin
      cnt <= cnt + 2'd1;
      valid_a <= (cnt == 2'd0);
    end
    va_sh <= {va_sh[2:0], valid_a};
  end
  wire valid_b = (boff == 0) ? valid_a : va_sh[boff - 1];

  // ------------------------------------------------------------ DMA model
  reg  [131:0] mem [0:DEPTH-1];
  initial $readmemh("stim.mem", mem);

  integer      pc = 0;
  integer      stall = 0;
  integer      tail = -1;           // divclk left after Q; -1 while running
  reg  [7:0]   en_div = 8'd0;
  reg          arm_t = 1'b0;
  reg  [63:0]  arm_len = 64'd0;
  wire [131:0] cmd = mem[pc];
  wire [3:0]   op = cmd[131:128];
  wire         s_axis_ready;
  wire         s_axis_valid = div_rstn && tail < 0 && stall == 0 && op == 4'd1;
  wire [127:0] s_axis_data = cmd[127:0];
  integer      n_beats = 0, n_unf = 0;

  always @(posedge divclk) begin
    if (div_rstn) begin
      if (tail > 0) tail <= tail - 1;
      else if (tail == 0) ;
      else if (stall > 0) stall <= stall - 1;
      else case (op)
        4'd1: if (s_axis_ready) begin pc <= pc + 1; n_beats <= n_beats + 1; end
        4'd2: begin stall <= cmd[31:0] - 1; pc <= pc + 1; end
        4'd3: begin en_div <= cmd[7:0]; pc <= pc + 1; end
        4'd4: begin arm_len <= cmd[63:0]; arm_t <= ~arm_t; pc <= pc + 1; end
        4'd5: tail <= cmd[31:0];
        default: begin $display("TB: bad op %0d at %0d", op, pc); $finish; end
      endcase
    end
  end

  // ------------------------------------------------------------ upack2, rfifo
  wire [7:0]  up_enable;
  wire        fifo_rd_en, fifo_rd_valid, fifo_rd_underflow;
  wire [15:0] fifo_rd_data [0:7];
  wire [15:0] dout_data [0:7];
  wire [7:0]  dout_valid_out;
  wire        dout_unf;
  reg  [7:0]  dac_en = 8'd0;          // axi_ad9361 dac_enable per lane (l_clk)
  always @(posedge l_clk) dac_en <= en_div;
  wire [7:0]  dac_valid = {{4{valid_b}}, {4{valid_a}}};

  always @(posedge divclk) if (fifo_rd_underflow) n_unf <= n_unf + 1;

  util_upack2 #(.NUM_OF_CHANNELS (8), .SAMPLE_DATA_WIDTH (16)) i_upack (
    .clk (divclk), .reset (~div_rstn),
    .enable_0 (up_enable[0]), .enable_1 (up_enable[1]), .enable_2 (up_enable[2]), .enable_3 (up_enable[3]),
    .enable_4 (up_enable[4]), .enable_5 (up_enable[5]), .enable_6 (up_enable[6]), .enable_7 (up_enable[7]),
    .fifo_rd_en (fifo_rd_en), .fifo_rd_valid (fifo_rd_valid), .fifo_rd_underflow (fifo_rd_underflow),
    .fifo_rd_data_0 (fifo_rd_data[0]), .fifo_rd_data_1 (fifo_rd_data[1]),
    .fifo_rd_data_2 (fifo_rd_data[2]), .fifo_rd_data_3 (fifo_rd_data[3]),
    .fifo_rd_data_4 (fifo_rd_data[4]), .fifo_rd_data_5 (fifo_rd_data[5]),
    .fifo_rd_data_6 (fifo_rd_data[6]), .fifo_rd_data_7 (fifo_rd_data[7]),
    .s_axis_valid (s_axis_valid), .s_axis_ready (s_axis_ready), .s_axis_data (s_axis_data));

  util_rfifo #(.NUM_OF_CHANNELS (8), .DIN_DATA_WIDTH (16), .DOUT_DATA_WIDTH (16),
               .DIN_ADDRESS_WIDTH (4)) i_rfifo (
    .din_rstn (div_rstn), .din_clk (divclk),
    .din_enable_0 (up_enable[0]), .din_valid_0 (fifo_rd_en), .din_valid_in_0 (fifo_rd_valid), .din_data_0 (fifo_rd_data[0]),
    .din_enable_1 (up_enable[1]), .din_valid_1 (),           .din_valid_in_1 (fifo_rd_valid), .din_data_1 (fifo_rd_data[1]),
    .din_enable_2 (up_enable[2]), .din_valid_2 (),           .din_valid_in_2 (fifo_rd_valid), .din_data_2 (fifo_rd_data[2]),
    .din_enable_3 (up_enable[3]), .din_valid_3 (),           .din_valid_in_3 (fifo_rd_valid), .din_data_3 (fifo_rd_data[3]),
    .din_enable_4 (up_enable[4]), .din_valid_4 (),           .din_valid_in_4 (fifo_rd_valid), .din_data_4 (fifo_rd_data[4]),
    .din_enable_5 (up_enable[5]), .din_valid_5 (),           .din_valid_in_5 (fifo_rd_valid), .din_data_5 (fifo_rd_data[5]),
    .din_enable_6 (up_enable[6]), .din_valid_6 (),           .din_valid_in_6 (fifo_rd_valid), .din_data_6 (fifo_rd_data[6]),
    .din_enable_7 (up_enable[7]), .din_valid_7 (),           .din_valid_in_7 (fifo_rd_valid), .din_data_7 (fifo_rd_data[7]),
    .din_unf (fifo_rd_underflow),
    .dout_rst (dout_rst), .dout_clk (l_clk),
    .dout_enable_0 (dac_en[0]), .dout_valid_0 (dac_valid[0]), .dout_valid_out_0 (dout_valid_out[0]), .dout_data_0 (dout_data[0]),
    .dout_enable_1 (dac_en[1]), .dout_valid_1 (dac_valid[1]), .dout_valid_out_1 (dout_valid_out[1]), .dout_data_1 (dout_data[1]),
    .dout_enable_2 (dac_en[2]), .dout_valid_2 (dac_valid[2]), .dout_valid_out_2 (dout_valid_out[2]), .dout_data_2 (dout_data[2]),
    .dout_enable_3 (dac_en[3]), .dout_valid_3 (dac_valid[3]), .dout_valid_out_3 (dout_valid_out[3]), .dout_data_3 (dout_data[3]),
    .dout_enable_4 (dac_en[4]), .dout_valid_4 (dac_valid[4]), .dout_valid_out_4 (dout_valid_out[4]), .dout_data_4 (dout_data[4]),
    .dout_enable_5 (dac_en[5]), .dout_valid_5 (dac_valid[5]), .dout_valid_out_5 (dout_valid_out[5]), .dout_data_5 (dout_data[5]),
    .dout_enable_6 (dac_en[6]), .dout_valid_6 (dac_valid[6]), .dout_valid_out_6 (dout_valid_out[6]), .dout_data_6 (dout_data[6]),
    .dout_enable_7 (dac_en[7]), .dout_valid_7 (dac_valid[7]), .dout_valid_out_7 (dout_valid_out[7]), .dout_data_7 (dout_data[7]),
    .dout_unf (dout_unf));

  // ------------------------------------------------------------ the checker
  reg          clear = 1'b0;
  reg  [63:0]  length = 64'd0;
  reg          arm_d = 1'b0;
  wire [479:0] status;
  always @(posedge l_clk) begin
    arm_d <= arm_t;
    clear <= arm_t ^ arm_d;
    if (arm_t ^ arm_d) length <= arm_len;
  end

  tx_pattern_check dut (
    .clk (l_clk), .clear (clear), .length (length),
    .valid_a (dout_valid_out[0]), .valid_b (dout_valid_out[4]), .enable (dac_en),
    .data_0 (dout_data[0]), .data_1 (dout_data[1]), .data_2 (dout_data[2]), .data_3 (dout_data[3]),
    .data_4 (dout_data[4]), .data_5 (dout_data[5]), .data_6 (dout_data[6]), .data_7 (dout_data[7]),
    .status (status));

  // ------------------------------------------------------------ record
  integer f, tk = 0, n_strobes = 0, w;
  initial f = $fopen("rec.txt", "w");
  always @(posedge l_clk) tk <= tk + 1;
  always @(negedge l_clk) begin
    if (clear) $fwrite(f, "A %0d %0d\n", tk + 1, length);
    if (dout_valid_out[0] || dout_valid_out[4]) begin
      n_strobes = n_strobes + 1;
      $fwrite(f, "V %0d %0d %0d %h %h %h %h %h %h %h %h %h\n", tk + 1,
              dout_valid_out[0], dout_valid_out[4], dac_en,
              dout_data[0], dout_data[1], dout_data[2], dout_data[3],
              dout_data[4], dout_data[5], dout_data[6], dout_data[7]);
    end
  end

  always @(posedge divclk)
    if (tail == 0) begin
      $fwrite(f, "Z");
      for (w = 0; w < 15; w = w + 1) $fwrite(f, " %h", status[32 * w +: 32]);
      $fwrite(f, "\n");
      $fclose(f);
      $display("TB: %0d beats, %0d strobes, %0d underflow cycles, boff %0d", n_beats, n_strobes,
               n_unf, boff);
      $finish;
    end

  initial begin
    #50_000_000;
    $display("TB: TIMEOUT at pc %0d", pc);
    $finish;
  end

endmodule
