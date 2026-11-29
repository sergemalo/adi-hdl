// ***************************************************************************
// ARGUS-93 (RnP): read-only status of the spectrum block, on AXI-Lite (ADI's
// up_axi). Spec: RnP docs/spec/spectrum.md, section 3.7.
//
// Two snapshots, each taken whole in its own clock domain and carried to
// s_axi_aclk by util_cdc's sync_data (a handshake: the words of a snapshot
// are always from the same clock edge):
//   - st_clk (clk side, CLK_WORDS words) at word 0x10 + i;
//   - st_l (l_clk side, L_WORDS words) at word 0x20 + i.
// A snapshot refreshes every few clocks of the slower of its two clocks. If
// l_clk stops, the l_clk snapshot stops too: its cycle counter shows it.
//
// Word 0x00: version; 0x03: magic 'SPST'. Writes are accepted and ignored:
// nothing in the block is writable.
// ***************************************************************************

`timescale 1ns/100ps

module argus_spectrum_status #(
  parameter CLK_WORDS = 12,
  parameter L_WORDS = 9
) (
  input                       clk,
  input  [32*CLK_WORDS-1:0]   st_clk,
  input                       l_clk,
  input  [32*L_WORDS-1:0]     st_l,

  input                       s_axi_aclk,
  input                       s_axi_aresetn,
  input                       s_axi_awvalid,
  input   [15:0]              s_axi_awaddr,
  input   [ 2:0]              s_axi_awprot,
  output                      s_axi_awready,
  input                       s_axi_wvalid,
  input   [31:0]              s_axi_wdata,
  input   [ 3:0]              s_axi_wstrb,
  output                      s_axi_wready,
  output                      s_axi_bvalid,
  output  [ 1:0]              s_axi_bresp,
  input                       s_axi_bready,
  input                       s_axi_arvalid,
  input   [15:0]              s_axi_araddr,
  input   [ 2:0]              s_axi_arprot,
  output                      s_axi_arready,
  output                      s_axi_rvalid,
  output  [ 1:0]              s_axi_rresp,
  output  [31:0]              s_axi_rdata,
  input                       s_axi_rready
);

  localparam [31:0] VERSION = 32'h0001_0000;
  localparam [31:0] MAGIC   = 32'h5350_5354;   // 'SPST'

  wire [32*CLK_WORDS-1:0] up_st_clk;
  wire [32*L_WORDS-1:0]   up_st_l;

  sync_data #(.NUM_OF_BITS(32 * CLK_WORDS), .ASYNC_CLK(1)) i_status_clk_sync (
    .in_clk(clk), .in_data(st_clk), .out_clk(s_axi_aclk), .out_data(up_st_clk));
  sync_data #(.NUM_OF_BITS(32 * L_WORDS), .ASYNC_CLK(1)) i_status_l_sync (
    .in_clk(l_clk), .in_data(st_l), .out_clk(s_axi_aclk), .out_data(up_st_l));

  wire        up_wreq, up_rreq;
  wire [13:0] up_waddr, up_raddr;
  wire [31:0] up_wdata;
  reg         up_wack = 1'b0, up_rack = 1'b0, up_rreq_d = 1'b0;
  reg  [31:0] up_rdata = 32'd0;

  up_axi #(.AXI_ADDRESS_WIDTH(16)) i_up_axi (
    .up_rstn(s_axi_aresetn), .up_clk(s_axi_aclk),
    .up_axi_awvalid(s_axi_awvalid), .up_axi_awaddr(s_axi_awaddr), .up_axi_awready(s_axi_awready),
    .up_axi_wvalid(s_axi_wvalid), .up_axi_wdata(s_axi_wdata), .up_axi_wstrb(s_axi_wstrb),
    .up_axi_wready(s_axi_wready), .up_axi_bvalid(s_axi_bvalid), .up_axi_bresp(s_axi_bresp),
    .up_axi_bready(s_axi_bready), .up_axi_arvalid(s_axi_arvalid), .up_axi_araddr(s_axi_araddr),
    .up_axi_arready(s_axi_arready), .up_axi_rvalid(s_axi_rvalid), .up_axi_rresp(s_axi_rresp),
    .up_axi_rdata(s_axi_rdata), .up_axi_rready(s_axi_rready),
    .up_wreq(up_wreq), .up_waddr(up_waddr), .up_wdata(up_wdata), .up_wack(up_wack),
    .up_rreq(up_rreq), .up_raddr(up_raddr), .up_rdata(up_rdata), .up_rack(up_rack));

  always @(posedge s_axi_aclk) begin
    if (!s_axi_aresetn) begin
      up_wack <= 1'b0;
      up_rack <= 1'b0;
      up_rreq_d <= 1'b0;
      up_rdata <= 32'd0;
    end else begin
      up_wack <= up_wreq;                          // accepted, ignored
      up_rreq_d <= up_rreq;
      up_rack <= up_rreq_d;
      if (up_rreq_d) begin
        if (up_raddr == 14'h000)
          up_rdata <= VERSION;
        else if (up_raddr == 14'h003)
          up_rdata <= MAGIC;
        else if (up_raddr >= 14'h010 && up_raddr < 14'h010 + CLK_WORDS)
          up_rdata <= up_st_clk[32 * (up_raddr - 14'h010) +: 32];
        else if (up_raddr >= 14'h020 && up_raddr < 14'h020 + L_WORDS)
          up_rdata <= up_st_l[32 * (up_raddr - 14'h020) +: 32];
        else
          up_rdata <= 32'd0;
      end else
        up_rdata <= 32'd0;
    end
  end

endmodule
