// ***************************************************************************
// ARGUS-93 (RnP): capture of one set (one side, 4 channels) at the
// converters. Spec: RnP docs/spec/spectrum.md, sections 3.1 and 3.2.
//
// l_clk side (both axi_ad9361 cores run on chip A's l_clk):
//   - each lane is registered on its own core's valid: RX adc_data[11:0],
//     TX dac_data[15:4];
//   - the strobe is chip A's valid, one l_clk later; on it, all 4 channels
//     are taken together. That is util_wfifo's rule (util_wfifo.v:162-214),
//     so a capture pairs chip A's and chip B's samples as a recording does;
//   - a start event (from clk) arms the capture of one side; from the next
//     strobe of that side, N strobes are written: CH0 into a dual-clock FIFO
//     (512 words) to the FFT, CH1 to CH3 into one N x 72-bit buffer; the
//     stamp (the side's strobe count since reset) of the first one goes into
//     a 16-entry dual-clock FIFO; after the N-th, a done event goes to clk;
//   - a CH0 word that finds the FIFO full is lost and sets ovf (sticky).
// clk side (sys_250m_clk): the start inputs, done, the two FIFO outputs, the
//   buffer's read port (three stages, always enabled: rd_data is the word
//   addressed three clocks before) and ovf, synchronized.
//
// The buffer is 8 banks of N/8 x 72 bits. Each bank's read is registered
// twice with no logic between (Vivado puts the second register in the BRAM),
// then an 8:1 mux in the fabric feeds rd_data. Left to itself, Vivado built
// one 8-deep BRAM cascade into a mux: +0.21 ns of slack at 250 MHz out of
// context; CASCADE_HEIGHT 4 gave +0.51 ns but 144 BRAM36 instead of 128.
//
// The buffer is written only between a start event and its done event, and
// read only after the done event, so its two ports never use one word at the
// same time. The l_clk side is reset only by rst (clk), synchronized: the
// cores' own rst is not used. l_clk may not run during that reset (the radio
// is configured later, by Linux), so every l_clk-side register also has an
// initial value, which the FPGA's configuration loads.
//
// Fault hooks for the negative controls of the xsim ladder only (never
// defined in a build): ARGUS_SPECTRUM_FAULT_CH_SWAP (CH1 and CH2 swapped),
// ARGUS_SPECTRUM_FAULT_CH_LATE (CH3 one sample late),
// ARGUS_SPECTRUM_FAULT_SIDE_SWAP (each side captures the other side's data),
// ARGUS_SPECTRUM_FAULT_STAMP_OFF (stamp one strobe late),
// ARGUS_SPECTRUM_FAULT_TX_LOW_BITS (TX takes dac_data[11:0]),
// ARGUS_SPECTRUM_FAULT_STATUS (the status counts only RX start events).
// ***************************************************************************

`timescale 1ns/100ps

module argus_spectrum_capture #(
  parameter LOG2N = 16
) (
  input             l_clk,
  input             adc_valid_a,
  input      [15:0] adc_data_a_i0, adc_data_a_q0, adc_data_a_i1, adc_data_a_q1,
  input             adc_valid_b,
  input      [15:0] adc_data_b_i0, adc_data_b_q0, adc_data_b_i1, adc_data_b_q1,
  input             dac_valid_a,
  input      [15:0] dac_data_a_i0, dac_data_a_q0, dac_data_a_i1, dac_data_a_q1,
  input             dac_valid_b,
  input      [15:0] dac_data_b_i0, dac_data_b_q0, dac_data_b_i1, dac_data_b_q1,

  input             clk,
  input             rst,
  input             start_rx,
  input             start_tx,
  output            done,
  output            ch0_valid,
  input             ch0_ready,
  output     [23:0] ch0_data,          // {Q[23:12], I[11:0]}
  output            stamp_valid,
  input             stamp_ready,
  output     [63:0] stamp_data,
  input  [LOG2N-1:0] rd_addr,
  output reg [71:0] rd_data,           // {CH3, CH2, CH1}, each {Q, I}
  output            ovf,
  output [32*9-1:0] dbg_l              // l_clk side, for argus_spectrum_status
);

  localparam N = 1 << LOG2N;

  wire ch0_s_ready;                    // CH0 FIFO's write side ready

  // ------------------------------------------------------------ l_clk side
  wire rst_l;
  sync_bits #(.NUM_OF_BITS(1), .ASYNC_CLK(1)) i_rst_sync (
    .in_bits(rst), .out_resetn(1'b1), .out_clk(l_clk), .out_bits(rst_l));

  // each lane on its own valid
  reg [11:0] ra_i0 = 0, ra_q0 = 0, ra_i1 = 0, ra_q1 = 0, rb_i0 = 0, rb_q0 = 0, rb_i1 = 0, rb_q1 = 0;
  reg [11:0] ta_i0 = 0, ta_q0 = 0, ta_i1 = 0, ta_q1 = 0, tb_i0 = 0, tb_q0 = 0, tb_i1 = 0, tb_q1 = 0;
`ifdef ARGUS_SPECTRUM_FAULT_TX_LOW_BITS
  `define ARGUS_TX_BITS 11:0
`else
  `define ARGUS_TX_BITS 15:4
`endif
  always @(posedge l_clk) begin
    if (adc_valid_a) begin
      ra_i0 <= adc_data_a_i0[11:0]; ra_q0 <= adc_data_a_q0[11:0];
      ra_i1 <= adc_data_a_i1[11:0]; ra_q1 <= adc_data_a_q1[11:0];
    end
    if (adc_valid_b) begin
      rb_i0 <= adc_data_b_i0[11:0]; rb_q0 <= adc_data_b_q0[11:0];
      rb_i1 <= adc_data_b_i1[11:0]; rb_q1 <= adc_data_b_q1[11:0];
    end
    if (dac_valid_a) begin
      ta_i0 <= dac_data_a_i0[`ARGUS_TX_BITS]; ta_q0 <= dac_data_a_q0[`ARGUS_TX_BITS];
      ta_i1 <= dac_data_a_i1[`ARGUS_TX_BITS]; ta_q1 <= dac_data_a_q1[`ARGUS_TX_BITS];
    end
    if (dac_valid_b) begin
      tb_i0 <= dac_data_b_i0[`ARGUS_TX_BITS]; tb_q0 <= dac_data_b_q0[`ARGUS_TX_BITS];
      tb_i1 <= dac_data_b_i1[`ARGUS_TX_BITS]; tb_q1 <= dac_data_b_q1[`ARGUS_TX_BITS];
    end
  end
`undef ARGUS_TX_BITS

  // strobes (chip A's valid, one l_clk later) and their counts
  reg        str_rx = 1'b0, str_tx = 1'b0;
  reg [63:0] cnt_rx = 64'd0, cnt_tx = 64'd0;
  always @(posedge l_clk) begin
    str_rx <= adc_valid_a;
    str_tx <= dac_valid_a;
    if (rst_l) begin
      cnt_rx <= 64'd0;
      cnt_tx <= 64'd0;
    end else begin
      if (str_rx) cnt_rx <= cnt_rx + 1'b1;
      if (str_tx) cnt_tx <= cnt_tx + 1'b1;
    end
  end

  // start events
  // one sync_event per event: with two, sync_event carries them on a held
  // register that needs its own constraint (report_cdc: CDC-4)
  wire st_rx_l, st_tx_l;
  sync_event #(.NUM_OF_EVENTS(1), .ASYNC_CLK(1)) i_start_rx_sync (
    .in_clk(clk), .in_event(start_rx), .out_clk(l_clk), .out_event(st_rx_l));
  sync_event #(.NUM_OF_EVENTS(1), .ASYNC_CLK(1)) i_start_tx_sync (
    .in_clk(clk), .in_event(start_tx), .out_clk(l_clk), .out_event(st_tx_l));

  reg            armed = 1'b0, active = 1'b0, side_l = 1'b0, done_l = 1'b0;
  reg [LOG2N:0]  wcnt = 'd0;
  reg            ovf_l = 1'b0;
  wire           strobe = side_l ? str_tx : str_rx;
  wire           we = strobe & (armed | active);
  wire           first = we & armed;
`ifdef ARGUS_SPECTRUM_FAULT_SIDE_SWAP
  wire           dside = ~side_l;
`else
  wire           dside = side_l;
`endif
  wire [23:0]    c0 = dside ? {ta_q0, ta_i0} : {ra_q0, ra_i0};
  wire [23:0]    c1 = dside ? {ta_q1, ta_i1} : {ra_q1, ra_i1};
  wire [23:0]    c2 = dside ? {tb_q0, tb_i0} : {rb_q0, rb_i0};
  wire [23:0]    c3_now = dside ? {tb_q1, tb_i1} : {rb_q1, rb_i1};
`ifdef ARGUS_SPECTRUM_FAULT_CH_LATE
  reg  [23:0]    c3_prev = 24'd0;
  always @(posedge l_clk) if (we) c3_prev <= c3_now;
  wire [23:0]    c3 = c3_prev;
`else
  wire [23:0]    c3 = c3_now;
`endif
  wire [63:0]    stamp_now = side_l ? cnt_tx : cnt_rx;

  reg done_w = 1'b0;                   // the N-th strobe; done_l follows its write
  always @(posedge l_clk) begin
    done_w <= 1'b0;
    done_l <= done_w;
    if (rst_l) begin
      armed <= 1'b0;
      active <= 1'b0;
      side_l <= 1'b0;
      wcnt <= 'd0;
      ovf_l <= 1'b0;
    end else begin
      if (st_rx_l | st_tx_l) begin
        armed <= 1'b1;
        side_l <= st_tx_l;
        wcnt <= 'd0;
      end else if (we) begin
        armed <= 1'b0;
        active <= wcnt != N - 1;
        done_w <= wcnt == N - 1;
        wcnt <= wcnt + 1'b1;
      end
      if (we && !ch0_s_ready)
        ovf_l <= 1'b1;
    end
  end

  // the buffer: CH1 to CH3, 8 banks of N/8 x 72 bits
`ifdef ARGUS_SPECTRUM_FAULT_CH_SWAP
  wire [71:0] buf_word = {c3, c1, c2};
`else
  wire [71:0] buf_word = {c3, c2, c1};
`endif
  localparam BA = LOG2N - 3;           // address bits inside a bank
  // one register stage before the 128 block RAMs (side_l's fan-out)
  reg  [71:0] w_data = 72'd0;
  reg  [LOG2N-1:0] w_addr = 'd0;
  reg         w_en = 1'b0;
  always @(posedge l_clk) begin
    w_data <= buf_word;
    w_addr <= wcnt[LOG2N-1:0];
    w_en <= we;
  end
  wire [71:0] bank_q [0:7];
  genvar b;
  generate for (b = 0; b < 8; b = b + 1) begin : g_bank
    (* ram_style = "block" *) reg [71:0] mem [0:(1 << BA) - 1];
    reg [71:0] q1, q2;
    always @(posedge l_clk)
      if (w_en && w_addr[LOG2N-1:BA] == b) mem[w_addr[BA-1:0]] <= w_data;
    always @(posedge clk) begin
      q1 <= mem[rd_addr[BA-1:0]];
      q2 <= q1;
    end
    assign bank_q[b] = q2;
  end endgenerate

  // ---------------------------------------------------------- clock crossings
  util_axis_fifo #(
    .DATA_WIDTH(24), .ADDRESS_WIDTH(9), .ASYNC_CLK(1), .M_AXIS_REGISTERED(1),
    .ALMOST_EMPTY_THRESHOLD(9'd1), .ALMOST_FULL_THRESHOLD(9'd1)
  ) i_ch0_fifo (
    .m_axis_aclk(clk), .m_axis_aresetn(~rst),
    .m_axis_ready(ch0_ready), .m_axis_valid(ch0_valid), .m_axis_data(ch0_data),
    .m_axis_tkeep(), .m_axis_tlast(), .m_axis_level(), .m_axis_empty(), .m_axis_almost_empty(),
    .s_axis_aclk(l_clk), .s_axis_aresetn(~rst_l),
    .s_axis_ready(ch0_s_ready), .s_axis_valid(we), .s_axis_data(c0),
    .s_axis_tkeep(3'h7), .s_axis_tlast(1'b0),
    .s_axis_room(), .s_axis_full(), .s_axis_almost_full());

`ifdef ARGUS_SPECTRUM_FAULT_STAMP_OFF
  wire [63:0] stamp_in = stamp_now + 1'b1;
`else
  wire [63:0] stamp_in = stamp_now;
`endif
  util_axis_fifo #(
    .DATA_WIDTH(64), .ADDRESS_WIDTH(4), .ASYNC_CLK(1), .M_AXIS_REGISTERED(1),
    .ALMOST_EMPTY_THRESHOLD(4'd1), .ALMOST_FULL_THRESHOLD(4'd1)
  ) i_stamp_fifo (
    .m_axis_aclk(clk), .m_axis_aresetn(~rst),
    .m_axis_ready(stamp_ready), .m_axis_valid(stamp_valid), .m_axis_data(stamp_data),
    .m_axis_tkeep(), .m_axis_tlast(), .m_axis_level(), .m_axis_empty(), .m_axis_almost_empty(),
    .s_axis_aclk(l_clk), .s_axis_aresetn(~rst_l),
    .s_axis_ready(), .s_axis_valid(first), .s_axis_data(stamp_in),
    .s_axis_tkeep(8'hFF), .s_axis_tlast(1'b0),
    .s_axis_room(), .s_axis_full(), .s_axis_almost_full());

  sync_event #(.NUM_OF_EVENTS(1), .ASYNC_CLK(1)) i_done_sync (
    .in_clk(l_clk), .in_event(done_l), .out_clk(clk), .out_event(done));

  // status (l_clk side): counters from the FPGA's configuration, never reset
  reg [31:0] n_lclk = 32'd0, n_vb_rx = 32'd0, n_vb_tx = 32'd0;
  reg [31:0] n_starts = 32'd0, n_dones = 32'd0, n_first = 32'd0;
  always @(posedge l_clk) begin
    n_lclk <= n_lclk + 1'b1;
    if (adc_valid_b) n_vb_rx <= n_vb_rx + 1'b1;
    if (dac_valid_b) n_vb_tx <= n_vb_tx + 1'b1;
`ifdef ARGUS_SPECTRUM_FAULT_STATUS
    if (st_rx_l) n_starts <= n_starts + 1'b1;          // TX starts not counted
`else
    if (st_rx_l | st_tx_l) n_starts <= n_starts + 1'b1;
`endif
    if (done_l) n_dones <= n_dones + 1'b1;
    if (first) n_first <= n_first + 1'b1;
  end
  wire [16:0] wcnt17 = wcnt;           // LOG2N <= 16
  wire [31:0] l_state = {9'd0, wcnt17, ch0_s_ready, rst_l, ovf_l, side_l, active, armed};
  assign dbg_l = {n_first, n_dones, n_starts, n_vb_tx, n_vb_rx,
                  cnt_tx[31:0], cnt_rx[31:0], n_lclk, l_state};

  sync_bits #(.NUM_OF_BITS(1), .ASYNC_CLK(1)) i_ovf_sync (
    .in_bits(ovf_l), .out_resetn(~rst), .out_clk(clk), .out_bits(ovf));

  // ------------------------------------------------------------ clk side
  reg [2:0] sel1, sel2;
  always @(posedge clk) begin
    sel1 <= rd_addr[LOG2N-1:BA];
    sel2 <= sel1;
    rd_data <= bank_q[sel2];
  end

endmodule
