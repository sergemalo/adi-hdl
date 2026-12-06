`timescale 1ns/1ps
// ARGUS-122: the controllers' ID word, set per instance (ID_VALUE).
//
// Six controllers as system_bd.tcl places them (RX and TX IQO, FIR, PHASE),
// each with the ID_VALUE the runner read from system_bd.tcl's table (defines
// RX_IQ_ID ... TX_PHASE_ID, 32'h...), and three more with no ID_VALUE given,
// which must keep CRPA's values. The bench reads word 0 of each over AXI and
// compares it with the expected name, written here as text ("RIQ8"), not as
// the hex the table holds.
//
// A define left out instantiates that controller without ID_VALUE, as a
// block design that forgot to set it (run_id_sims.sh, neg_default).
//
// Prints one "ID cell read expected OK|BAD" line per controller, then
// "TB: PASS 9/9" or "TB: FAIL n/9".

module tb_ctrl_ids;

  localparam N = 9;

  reg a_clk = 1'b0;
  always #5 a_clk = ~a_clk;            // AXI, 100 MHz
  reg a_rstn = 1'b0;

  reg  [N-1:0] arvalid = 0;
  reg  [15:0]  araddr = 0;
  wire [N-1:0] arready, rvalid;
  wire [31:0]  rdata [0:N-1];

  // the expected IDs, as text, and the cell names
  reg [31:0] want [0:N-1];
  reg [8*16-1:0] cname [0:N-1];
  initial begin
    want[0] = "RIQ8"; cname[0] = "rx_iq_ctrl";
    want[1] = "TIQ8"; cname[1] = "tx_iq_ctrl";
    want[2] = "RFI8"; cname[2] = "rx_fir_ctrl";
    want[3] = "TFI8"; cname[3] = "tx_fir_ctrl";
    want[4] = "RPH4"; cname[4] = "rx_phase_ctrl";
    want[5] = "TPH4"; cname[5] = "tx_phase_ctrl";
    want[6] = "IQC8"; cname[6] = "iq default";
    want[7] = "FIR8"; cname[7] = "fir default";
    want[8] = "PHG4"; cname[8] = "phase default";
  end

  // ------------------------------------------------------------ controllers
  // Write channels tied off: the bench only reads.
`define IQ_PORTS(k) \
    .override_en(), .pattern_mode(), .pattern_hold(), .dc_flat(), .seed_flat(), \
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn), \
    .s_axi_awvalid(1'b0), .s_axi_awaddr(16'd0), .s_axi_awprot(3'd0), .s_axi_awready(), \
    .s_axi_wvalid(1'b0), .s_axi_wdata(32'd0), .s_axi_wstrb(4'h0), .s_axi_wready(), \
    .s_axi_bvalid(), .s_axi_bresp(), .s_axi_bready(1'b1), \
    .s_axi_arvalid(arvalid[k]), .s_axi_araddr(araddr), .s_axi_arprot(3'd0), .s_axi_arready(arready[k]), \
    .s_axi_rvalid(rvalid[k]), .s_axi_rresp(), .s_axi_rdata(rdata[k]), .s_axi_rready(1'b1)
`define FIR_PORTS(k) \
    .coeff_flat0(), .coeff_flat1(), .active_sel(), .coeff_frac(), \
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn), \
    .s_axi_awvalid(1'b0), .s_axi_awaddr(16'd0), .s_axi_awprot(3'd0), .s_axi_awready(), \
    .s_axi_wvalid(1'b0), .s_axi_wdata(32'd0), .s_axi_wstrb(4'h0), .s_axi_wready(), \
    .s_axi_bvalid(), .s_axi_bresp(), .s_axi_bready(1'b1), \
    .s_axi_arvalid(arvalid[k]), .s_axi_araddr(araddr), .s_axi_arprot(3'd0), .s_axi_arready(arready[k]), \
    .s_axi_rvalid(rvalid[k]), .s_axi_rresp(), .s_axi_rdata(rdata[k]), .s_axi_rready(1'b1)
`define PHASE_PORTS(k) \
    .active_sel(), .coeff_frac_o(), .a_bank0(), .b_bank0(), .a_bank1(), .b_bank1(), \
    .s_axi_aclk(a_clk), .s_axi_aresetn(a_rstn), \
    .s_axi_awaddr(16'd0), .s_axi_awprot(3'd0), .s_axi_awvalid(1'b0), .s_axi_awready(), \
    .s_axi_wdata(32'd0), .s_axi_wstrb(4'h0), .s_axi_wvalid(1'b0), .s_axi_wready(), \
    .s_axi_bresp(), .s_axi_bvalid(), .s_axi_bready(1'b1), \
    .s_axi_araddr(araddr), .s_axi_arprot(3'd0), .s_axi_arvalid(arvalid[k]), .s_axi_arready(arready[k]), \
    .s_axi_rdata(rdata[k]), .s_axi_rresp(), .s_axi_rvalid(rvalid[k]), .s_axi_rready(1'b1)

`ifdef RX_IQ_ID
  axi_iq_ctrl #(.ID_VALUE(`RX_IQ_ID)) rx_iq (`IQ_PORTS(0));
`else
  axi_iq_ctrl rx_iq (`IQ_PORTS(0));
`endif
`ifdef TX_IQ_ID
  axi_iq_ctrl #(.ID_VALUE(`TX_IQ_ID)) tx_iq (`IQ_PORTS(1));
`else
  axi_iq_ctrl tx_iq (`IQ_PORTS(1));
`endif
`ifdef RX_FIR_ID
  axi_fir_ctrl #(.NUM_COEFF(21), .ID_VALUE(`RX_FIR_ID)) rx_fir (`FIR_PORTS(2));
`else
  axi_fir_ctrl #(.NUM_COEFF(21)) rx_fir (`FIR_PORTS(2));
`endif
`ifdef TX_FIR_ID
  axi_fir_ctrl #(.NUM_COEFF(21), .ID_VALUE(`TX_FIR_ID)) tx_fir (`FIR_PORTS(3));
`else
  axi_fir_ctrl #(.NUM_COEFF(21)) tx_fir (`FIR_PORTS(3));
`endif
`ifdef RX_PHASE_ID
  axi_phase_ctrl #(.ID_VALUE(`RX_PHASE_ID)) rx_phase (`PHASE_PORTS(4));
`else
  axi_phase_ctrl rx_phase (`PHASE_PORTS(4));
`endif
`ifdef TX_PHASE_ID
  axi_phase_ctrl #(.ID_VALUE(`TX_PHASE_ID)) tx_phase (`PHASE_PORTS(5));
`else
  axi_phase_ctrl tx_phase (`PHASE_PORTS(5));
`endif
  axi_iq_ctrl                         iq_def    (`IQ_PORTS(6));
  axi_fir_ctrl #(.NUM_COEFF(21))      fir_def   (`FIR_PORTS(7));
  axi_phase_ctrl                      phase_def (`PHASE_PORTS(8));

  // ------------------------------------------------------------ reads
  reg [31:0] got;
  task rd(input integer b, input [15:0] a);
    integer t;
    begin
      @(posedge a_clk);
      araddr <= a; arvalid[b] <= 1'b1;
      @(posedge a_clk); t = 0;
      while (!arready[b] && t < 100) begin @(posedge a_clk); t = t + 1; end
      arvalid[b] <= 1'b0;
      while (!rvalid[b] && t < 200) begin @(posedge a_clk); t = t + 1; end
      got = rvalid[b] ? rdata[b] : 32'hDEADDEAD;   // no answer: a value no ID has
    end
  endtask

  integer k, ok;
  initial begin
    repeat (10) @(posedge a_clk);
    a_rstn <= 1'b1;
    repeat (10) @(posedge a_clk);
    ok = 0;
    for (k = 0; k < N; k = k + 1) begin
      rd(k, 16'h0000);
      $display("ID %-14s read %h \"%s\" expected \"%s\" %s", cname[k], got, got, want[k],
               got === want[k] ? "OK" : "BAD");
      if (got === want[k]) ok = ok + 1;
    end
    $display("TB: %s %0d/%0d", ok == N ? "PASS" : "FAIL", ok, N);
    $finish;
  end

endmodule
