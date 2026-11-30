`timescale 1ns/100ps
// ARGUS-108: the RX input delays' startup load, as axi_ad9361_lvds_if.v
// wires them on the ZCU102: 7 ad_data_in (6 data lanes, then the frame,
// which alone carries IODELAY_CTRL), FPGA_TECHNOLOGY 3 (UltraScale+), COUNT
// mode, DELAY_REFCLK_FREQUENCY 500, and up_delay_cntrl with INIT_DELAY 8
// (system_bd.tcl ADC_INIT_DELAY). The real IDELAYE3 unisim is the delay line.
//
//   +define+CTRL=0|1          IODELAY_CTRL of the frame lane (ARGUS-108: 0)
//   +define+FORCE_NOT_READY   delay_locked forced to 0 at up_delay_cntrl: chip
//                             B's state on the board (negative control)
//
// PASS when the controller reads ready, and every lane both reads 8 through
// the processor interface and holds 8 in its IDELAYE3 (CNTVALUEOUT).
`ifndef CTRL
`define CTRL 0
`endif

module tb_ifdelay_init;

  localparam LANES = 7;
  localparam INIT = 8;

  reg up_clk = 0, rx_clk = 0, delay_clk = 0;
  always #5    up_clk = ~up_clk;       // 100 MHz, AXI-Lite
  always #2.03 rx_clk = ~rx_clk;       // ~245.76 MHz, l_clk at 61.44 MSPS
  always #1    delay_clk = ~delay_clk; // 500 MHz, sys_500m_clk

  reg up_rstn = 0;
  reg up_rreq = 0;
  reg [13:0] up_raddr = 0;
  wire [31:0] up_rdata;
  wire up_rack, up_wack;

  wire [LANES-1:0] up_dld;
  wire [LANES*5-1:0] up_dwdata, up_drdata;
  wire delay_rst, locked_s;
  wire [LANES-1:0] locked_n;

  genvar k;
  generate
    for (k = 0; k < LANES; k = k + 1) begin: g_lane
      ad_data_in #(
        .FPGA_TECHNOLOGY (3),
        .IODELAY_CTRL ((k == LANES - 1) ? `CTRL : 0),
        .IODELAY_GROUP ("dev_1_if_delay_group"),
        .REFCLK_FREQUENCY (500)
      ) i_lane (
        .rx_clk (rx_clk),
        .rx_data_in_p (1'b0),
        .rx_data_in_n (1'b1),
        .rx_data_p (),
        .rx_data_n (),
        .up_clk (up_clk),
        .up_dld (up_dld[k]),
        .up_dwdata (up_dwdata[k*5 +: 5]),
        .up_drdata (up_drdata[k*5 +: 5]),
        .delay_clk (delay_clk),
        .delay_rst (delay_rst),
        .delay_locked (locked_n[k]));
    end
  endgenerate
  assign locked_s = locked_n[LANES - 1];   // the frame lane's, as in axi_ad9361_lvds_if.v

`ifdef FORCE_NOT_READY
  wire locked_to_cntrl = 1'b0;
`else
  wire locked_to_cntrl = locked_s;
`endif

  up_delay_cntrl #(
    .INIT_DELAY (INIT),
    .DATA_WIDTH (LANES),
    .BASE_ADDRESS (6'h02)
  ) i_delay_cntrl (
    .delay_clk (delay_clk),
    .delay_rst (delay_rst),
    .delay_locked (locked_to_cntrl),
    .core_rst (1'b0),
    .up_dld (up_dld),
    .up_dwdata (up_dwdata),
    .up_drdata (up_drdata),
    .up_rstn (up_rstn),
    .up_clk (up_clk),
    .up_wreq (1'b0),
    .up_waddr (14'd0),
    .up_wdata (32'd0),
    .up_wack (up_wack),
    .up_rreq (up_rreq),
    .up_raddr (up_raddr),
    .up_rdata (up_rdata),
    .up_rack (up_rack));

  integer n, errors = 0;
  reg [31:0] word;

  task rd(input integer lane);
    begin
      @(posedge up_clk) begin up_rreq <= 1; up_raddr <= {6'h02, lane[7:0]}; end
      @(posedge up_clk) up_rreq <= 0;
      while (!up_rack) @(posedge up_clk);
      word = up_rdata;
    end
  endtask

  initial begin
    repeat (20) @(posedge up_clk);
    up_rstn <= 1;
    repeat (2000) @(posedge up_clk);       // 20 us: reset release, lock, init load
    $display("delay controller ready (frame lane): %0d; IODELAY_CTRL %0d", locked_s, `CTRL);
    for (n = 0; n < LANES; n = n + 1) begin
      rd(n);
      $display("lane %0d: read 0x%08X, IDELAYE3 holds %0d", n, word, up_drdata[n*5 +: 5]);
      if (word !== INIT) errors = errors + 1;
      if (up_drdata[n*5 +: 5] !== INIT) errors = errors + 1;
    end
    if (locked_to_cntrl !== 1'b1) errors = errors + 1;
    $display("RESULT: %s (%0d errors)", errors == 0 ? "PASS" : "FAIL", errors);
    $finish;
  end

endmodule
