`timescale 1ns/1ps
// argus_flags -- RnP's sticky flags, read and cleared over AXI4-Lite
// (ARGUS-118; RnP FPGA architecture, section 4). The register map is
// RnP docs/spec/argus-flags.md; summary (byte offsets):
//
//   0x000  ID           RO   0x41464C47 "AFLG"
//   0x004  SCRATCH      RW
//   0x008  RX_SAT       W1C  [7:0] FIR lanes 0-7, [15:8] PHASE lanes 0-7 (rx_clk)
//   0x00C  RX_CLIP      W1C  [7:0] clip flags, lanes 0-7; a 1 in any of [7:0]
//                            clears every flag and count (one shared clear)
//   0x010-0x02C  RX_CLIP_COUNT0-7  RO  rx_shift_clip's 32-bit counts
//   0x030  RX_PENDING   RO   [0] RX_SAT clear in flight, [1] RX_CLIP clear in flight
//   0x034  TX_SAT       W1C  as RX_SAT (tx_clk)
//   0x038  TX_PENDING   RO   [0] TX_SAT clear in flight, [1] TX_CHK arm in flight
//   0x040  TX_CHK_CTRL  W1   [0] clears and arms the TX pattern checker and
//                            latches TX_CHK_LENGTH; reads 0
//   0x044, 0x048  TX_CHK_LENGTH lo, hi  RW  N, the pattern file's frame count
//   0x04C-0x084  TX_CHK_STATE .. TX_CHK_FRAMES_CH3 hi  RO  the checker's 15
//                            status words (tx_pattern_check.v, ARGUS-119)
//   other offsets read 0
//
// Crossing (Serge, 2026-12-03, ARGUS-118 decision 1). Every sticky bit lives
// in its source domain, so a one-clock event in rx_clk (divclk) or tx_clk
// (l_clk) is never missed. A W1C write sends its mask to that domain with a
// toggle handshake (sync_bits); the source domain clears the masked bits on
// one clock, drops an event of a masked bit on that same clock (as
// rx_shift_clip does: no false positive from before the clear), and toggles
// its acknowledge. Each source domain's state -- sticky bits, clip flags and
// counts or checker words, and the acknowledges -- crosses back as one
// coherent snapshot (util_cdc sync_data). A clear has landed once its
// acknowledge arrives in a snapshot, and that snapshot already holds the
// cleared state: PENDING falls only then, so a read after PENDING reads 0
// never shows an event from before the clear. A write while a clear is in
// flight is queued and sent next; PENDING covers both. If the source clock
// stops, its PENDING bit stays 1. The arm carries TX_CHK_LENGTH the same way
// as a clear carries its mask: latched with the toggle, held until the
// acknowledge, taken in tx_clk on the clock that sends tx_chk_clear.
//
// up_xfer_status was not used: it ORs events over windows of 64 source
// clocks, so a window that began before a clear can arrive after it and set
// the bit again (a false positive; the bench's neg_xfer row shows it).
//
// The s_axi_aresetn reset clears SCRATCH, TX_CHK_LENGTH and the AXI shim
// only. The flags, counts and handshakes are not reset (they start at 0 when
// the bitstream loads): a reset in one domain alone would break the handshake.
//
// Clock-crossing constraints: argus_flags_constr.xdc.
//
// Fault variants, for the bench's negative controls only:
//   ARGUS_FLAGS_FAULT_W0_CLEAR  any write to a W1C or W1 register clears or arms
//                               (a write of 0 too)
//   ARGUS_FLAGS_FAULT_RAW_SYNC  RX_SAT and TX_SAT bits are sticky in the AXI
//                               domain, set by the raw event through a 2-FF
//                               synchronizer
//   ARGUS_FLAGS_FAULT_XFER      the same, the event through up_xfer_status
//   ARGUS_FLAGS_FAULT_LEN_LIVE  tx_chk_length takes TX_CHK_LENGTH as it is at
//                               the pulse, not as the arm took it

module argus_flags (
  // RX: divclk
  input  wire          rx_clk,
  input  wire          rx_fir_sat_0, rx_fir_sat_1, rx_fir_sat_2, rx_fir_sat_3,
  input  wire          rx_fir_sat_4, rx_fir_sat_5, rx_fir_sat_6, rx_fir_sat_7,
  input  wire          rx_phs_sat_0, rx_phs_sat_1, rx_phs_sat_2, rx_phs_sat_3,
  input  wire          rx_phs_sat_4, rx_phs_sat_5, rx_phs_sat_6, rx_phs_sat_7,
  input  wire [7:0]    rx_clip_flag,          // rx_shift_clip clip_flag
  input  wire [255:0]  rx_clip_count_flat,    // rx_shift_clip clip_count_flat
  output reg           rx_clip_clear = 1'b0,  // to rx_shift_clip clear: one rx_clk

  // TX: l_clk
  input  wire          tx_clk,
  input  wire          tx_fir_sat_0, tx_fir_sat_1, tx_fir_sat_2, tx_fir_sat_3,
  input  wire          tx_fir_sat_4, tx_fir_sat_5, tx_fir_sat_6, tx_fir_sat_7,
  input  wire          tx_phs_sat_0, tx_phs_sat_1, tx_phs_sat_2, tx_phs_sat_3,
  input  wire          tx_phs_sat_4, tx_phs_sat_5, tx_phs_sat_6, tx_phs_sat_7,
  input  wire [479:0]  tx_chk_status,         // checker word k = bits [32k+31:32k]
  output reg           tx_chk_clear = 1'b0,   // to the checker: one tx_clk
  output reg  [63:0]   tx_chk_length = 64'd0, // to the checker: N, from tx_chk_clear on

  // AXI4-Lite
  (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi, ASSOCIATED_RESET s_axi_aresetn" *)
  input  wire          s_axi_aclk,
  input  wire          s_axi_aresetn,
  input  wire          s_axi_awvalid,
  input  wire [15:0]   s_axi_awaddr,
  input  wire [2:0]    s_axi_awprot,
  output wire          s_axi_awready,
  input  wire          s_axi_wvalid,
  input  wire [31:0]   s_axi_wdata,
  input  wire [3:0]    s_axi_wstrb,
  output wire          s_axi_wready,
  output wire          s_axi_bvalid,
  output wire [1:0]    s_axi_bresp,
  input  wire          s_axi_bready,
  input  wire          s_axi_arvalid,
  input  wire [15:0]   s_axi_araddr,
  input  wire [2:0]    s_axi_arprot,
  output wire          s_axi_arready,
  output wire          s_axi_rvalid,
  output wire [1:0]    s_axi_rresp,
  output wire [31:0]   s_axi_rdata,
  input  wire          s_axi_rready
);

  localparam [31:0] ID_VALUE = 32'h41464C47;   // "AFLG"

  // word addresses (byte offset >> 2)
  localparam [13:0] A_ID = 14'h000, A_SCRATCH = 14'h001, A_RX_SAT = 14'h002,
                    A_RX_CLIP = 14'h003, A_RX_CNT0 = 14'h004, A_RX_PEND = 14'h00C,
                    A_TX_SAT = 14'h00D, A_TX_PEND = 14'h00E, A_TX_CHK_CTRL = 14'h010,
                    A_TX_LEN = 14'h011, A_TX_CHK0 = 14'h013;
  localparam        N_CHK = 15;           // checker status words

  wire [15:0] rx_sat_in = {rx_phs_sat_7, rx_phs_sat_6, rx_phs_sat_5, rx_phs_sat_4,
                           rx_phs_sat_3, rx_phs_sat_2, rx_phs_sat_1, rx_phs_sat_0,
                           rx_fir_sat_7, rx_fir_sat_6, rx_fir_sat_5, rx_fir_sat_4,
                           rx_fir_sat_3, rx_fir_sat_2, rx_fir_sat_1, rx_fir_sat_0};
  wire [15:0] tx_sat_in = {tx_phs_sat_7, tx_phs_sat_6, tx_phs_sat_5, tx_phs_sat_4,
                           tx_phs_sat_3, tx_phs_sat_2, tx_phs_sat_1, tx_phs_sat_0,
                           tx_fir_sat_7, tx_fir_sat_6, tx_fir_sat_5, tx_fir_sat_4,
                           tx_fir_sat_3, tx_fir_sat_2, tx_fir_sat_1, tx_fir_sat_0};

  // ------------------------------------------------------------ AXI side
  wire        up_clk  = s_axi_aclk;
  wire        up_rstn = s_axi_aresetn;
  wire        up_wreq, up_rreq;
  wire [13:0] up_waddr, up_raddr;
  wire [31:0] up_wdata;
  reg         up_wack  = 1'b0, up_rack = 1'b0;
  reg  [31:0] up_rdata = 32'd0;
  reg  [31:0] up_scratch = 32'd0;
  reg  [63:0] up_tx_len = 64'd0;

  // the snapshots, in up_clk
  wire [281:0] rx_snap;   // {clip_ack, sat_ack, sat[15:0], clip_flag[7:0], counts[255:0]}
  wire [497:0] tx_snap;   // {chk_ack,  sat_ack, sat[15:0], chk[479:0]}
  wire         rx_clip_ack_u = rx_snap[281], rx_sat_ack_u = rx_snap[280];
  wire         tx_chk_ack_u  = tx_snap[497], tx_sat_ack_u = tx_snap[496];

  // W1C / W1 writes: the mask each one sends
`ifdef ARGUS_FLAGS_FAULT_W0_CLEAR
  wire [15:0] w_rx_sat  = (up_wreq && up_waddr == A_RX_SAT)  ? 16'hffff : 16'd0;
  wire        w_rx_clip =  up_wreq && up_waddr == A_RX_CLIP;
  wire [15:0] w_tx_sat  = (up_wreq && up_waddr == A_TX_SAT)  ? 16'hffff : 16'd0;
  wire        w_tx_chk  =  up_wreq && up_waddr == A_TX_CHK_CTRL;
`else
  wire [15:0] w_rx_sat  = (up_wreq && up_waddr == A_RX_SAT)  ? up_wdata[15:0] : 16'd0;
  wire        w_rx_clip =  up_wreq && up_waddr == A_RX_CLIP && up_wdata[7:0] != 8'd0;
  wire [15:0] w_tx_sat  = (up_wreq && up_waddr == A_TX_SAT)  ? up_wdata[15:0] : 16'd0;
  wire        w_tx_chk  =  up_wreq && up_waddr == A_TX_CHK_CTRL && up_wdata[0];
`endif

  wire        rx_sat_req, rx_clip_req, tx_sat_req, tx_chk_req;
  wire [15:0] rx_sat_mask, tx_sat_mask;
  wire [63:0] tx_len_sent;              // TX_CHK_LENGTH as the arm took it
  wire        rx_sat_pend, rx_clip_pend, tx_sat_pend, tx_chk_pend;

  argus_flags_req #(.W(16)) i_afl_rx_sat_req (
    .clk(up_clk), .wmask(w_rx_sat), .ack(rx_sat_ack_u), .din(1'b0),
    .req(rx_sat_req), .mask(rx_sat_mask), .dout(), .pending(rx_sat_pend));
  argus_flags_req #(.W(1)) i_afl_rx_clip_req (
    .clk(up_clk), .wmask(w_rx_clip), .ack(rx_clip_ack_u), .din(1'b0),
    .req(rx_clip_req), .mask(), .dout(), .pending(rx_clip_pend));
  argus_flags_req #(.W(16)) i_afl_tx_sat_req (
    .clk(up_clk), .wmask(w_tx_sat), .ack(tx_sat_ack_u), .din(1'b0),
    .req(tx_sat_req), .mask(tx_sat_mask), .dout(), .pending(tx_sat_pend));
  // the arm carries TX_CHK_LENGTH; a LENGTH write after the arm's own write
  // is taken by that arm only if the arm is still queued
  argus_flags_req #(.W(1), .D(64)) i_afl_tx_chk_req (
    .clk(up_clk), .wmask(w_tx_chk), .ack(tx_chk_ack_u), .din(up_tx_len),
    .req(tx_chk_req), .mask(), .dout(tx_len_sent), .pending(tx_chk_pend));

  // RX_SAT and TX_SAT as read
`ifdef ARGUS_FLAGS_FAULT_RAW_SYNC
  wire [15:0] rx_sat_seen, tx_sat_seen;
  sync_bits #(.NUM_OF_BITS(16)) i_fault_rx (.in_bits(rx_sat_in), .out_resetn(1'b1),
    .out_clk(up_clk), .out_bits(rx_sat_seen));
  sync_bits #(.NUM_OF_BITS(16)) i_fault_tx (.in_bits(tx_sat_in), .out_resetn(1'b1),
    .out_clk(up_clk), .out_bits(tx_sat_seen));
`elsif ARGUS_FLAGS_FAULT_XFER
  wire [15:0] rx_sat_seen, tx_sat_seen;
  up_xfer_status #(.DATA_WIDTH(16)) i_fault_rx (.up_rstn(1'b1), .up_clk(up_clk),
    .up_data_status(rx_sat_seen), .d_rst(1'b0), .d_clk(rx_clk), .d_data_status(rx_sat_in));
  up_xfer_status #(.DATA_WIDTH(16)) i_fault_tx (.up_rstn(1'b1), .up_clk(up_clk),
    .up_data_status(tx_sat_seen), .d_rst(1'b0), .d_clk(tx_clk), .d_data_status(tx_sat_in));
`endif
`ifdef ARGUS_FLAGS_FAULT_RAW_SYNC
  `define ARGUS_FLAGS_FAULT_UP_STICKY
`elsif ARGUS_FLAGS_FAULT_XFER
  `define ARGUS_FLAGS_FAULT_UP_STICKY
`endif
`ifdef ARGUS_FLAGS_FAULT_UP_STICKY
  reg  [15:0] rx_sat_up = 16'd0, tx_sat_up = 16'd0;
  always @(posedge up_clk) begin
    rx_sat_up <= (rx_sat_up | rx_sat_seen) & ~w_rx_sat;
    tx_sat_up <= (tx_sat_up | tx_sat_seen) & ~w_tx_sat;
  end
  wire [15:0] rx_sat_rd = rx_sat_up, tx_sat_rd = tx_sat_up;
  wire [1:0]  rx_pend_rd = {rx_clip_pend, 1'b0}, tx_pend_rd = {tx_chk_pend, 1'b0};
`else
  wire [15:0] rx_sat_rd = rx_snap[279:264], tx_sat_rd = tx_snap[495:480];
  wire [1:0]  rx_pend_rd = {rx_clip_pend, rx_sat_pend}, tx_pend_rd = {tx_chk_pend, tx_sat_pend};
`endif

  always @(posedge up_clk) begin
    if (!up_rstn) begin
      up_wack    <= 1'b0;
      up_rack    <= 1'b0;
      up_rdata   <= 32'd0;
      up_scratch <= 32'd0;
      up_tx_len  <= 64'd0;
    end else begin
      up_wack <= up_wreq;
      up_rack <= up_rreq;
      if (up_wreq && up_waddr == A_SCRATCH)      up_scratch <= up_wdata;
      if (up_wreq && up_waddr == A_TX_LEN)       up_tx_len[31:0]  <= up_wdata;
      if (up_wreq && up_waddr == A_TX_LEN + 14'd1) up_tx_len[63:32] <= up_wdata;
      if (up_rreq) begin
        if (up_raddr == A_ID)                 up_rdata <= ID_VALUE;
        else if (up_raddr == A_SCRATCH)       up_rdata <= up_scratch;
        else if (up_raddr == A_RX_SAT)        up_rdata <= {16'd0, rx_sat_rd};
        else if (up_raddr == A_RX_CLIP)       up_rdata <= {24'd0, rx_snap[263:256]};
        else if (up_raddr >= A_RX_CNT0 && up_raddr < A_RX_CNT0 + 14'd8)
          up_rdata <= rx_snap[32 * (up_raddr - A_RX_CNT0) +: 32];
        else if (up_raddr == A_RX_PEND)       up_rdata <= {30'd0, rx_pend_rd};
        else if (up_raddr == A_TX_SAT)        up_rdata <= {16'd0, tx_sat_rd};
        else if (up_raddr == A_TX_PEND)       up_rdata <= {30'd0, tx_pend_rd};
        else if (up_raddr == A_TX_LEN)        up_rdata <= up_tx_len[31:0];
        else if (up_raddr == A_TX_LEN + 14'd1) up_rdata <= up_tx_len[63:32];
        else if (up_raddr >= A_TX_CHK0 && up_raddr < A_TX_CHK0 + N_CHK)
          up_rdata <= tx_snap[32 * (up_raddr - A_TX_CHK0) +: 32];
        else                                  up_rdata <= 32'd0;
      end
    end
  end

  // ------------------------------------------------------------ RX domain
  wire [1:0]  rx_req_s;                           // {clip, sat} toggles, synchronized
  reg  [1:0]  rx_req_d = 2'd0;
  reg  [15:0] rx_sat = 16'd0;
  reg         rx_sat_ack = 1'b0, rx_clip_ack = 1'b0;
  wire        rx_sat_edge  = rx_req_s[0] ^ rx_req_d[0];
  wire        rx_clip_edge = rx_req_s[1] ^ rx_req_d[1];
  wire [15:0] rx_sat_clr   = rx_sat_edge ? rx_sat_mask : 16'd0;   // stable since the toggle

  sync_bits #(.NUM_OF_BITS(2)) i_afl_rx_req_sync (.in_bits({rx_clip_req, rx_sat_req}),
    .out_resetn(1'b1), .out_clk(rx_clk), .out_bits(rx_req_s));

  always @(posedge rx_clk) begin
    rx_req_d      <= rx_req_s;
    rx_sat        <= (rx_sat | rx_sat_in) & ~rx_sat_clr;
    rx_sat_ack    <= rx_sat_ack ^ rx_sat_edge;
    // rx_shift_clip zeroes its flags and counts on the clock that takes
    // rx_clip_clear; the acknowledge toggles on that same clock
    rx_clip_clear <= rx_clip_edge;
    rx_clip_ack   <= rx_clip_ack ^ rx_clip_clear;
  end

  sync_data #(.NUM_OF_BITS(282)) i_afl_rx_sync (.in_clk(rx_clk),
    .in_data({rx_clip_ack, rx_sat_ack, rx_sat, rx_clip_flag, rx_clip_count_flat}),
    .out_clk(up_clk), .out_data(rx_snap));

  // ------------------------------------------------------------ TX domain
  wire [1:0]  tx_req_s;                           // {chk, sat}
  reg  [1:0]  tx_req_d = 2'd0;
  reg  [15:0] tx_sat = 16'd0;
  reg         tx_sat_ack = 1'b0, tx_chk_ack = 1'b0;
  wire        tx_sat_edge = tx_req_s[0] ^ tx_req_d[0];
  wire        tx_chk_edge = tx_req_s[1] ^ tx_req_d[1];
  wire [15:0] tx_sat_clr  = tx_sat_edge ? tx_sat_mask : 16'd0;

  sync_bits #(.NUM_OF_BITS(2)) i_afl_tx_req_sync (.in_bits({tx_chk_req, tx_sat_req}),
    .out_resetn(1'b1), .out_clk(tx_clk), .out_bits(tx_req_s));

  always @(posedge tx_clk) begin
    tx_req_d     <= tx_req_s;
    tx_sat       <= (tx_sat | tx_sat_in) & ~tx_sat_clr;
    tx_sat_ack   <= tx_sat_ack ^ tx_sat_edge;
    tx_chk_clear <= tx_chk_edge;
`ifdef ARGUS_FLAGS_FAULT_LEN_LIVE
    if (tx_chk_edge) tx_chk_length <= up_tx_len;
`else
    if (tx_chk_edge) tx_chk_length <= tx_len_sent;   // stable since the toggle
`endif
    tx_chk_ack   <= tx_chk_ack ^ tx_chk_clear;
  end

  sync_data #(.NUM_OF_BITS(498)) i_afl_tx_sync (.in_clk(tx_clk),
    .in_data({tx_chk_ack, tx_sat_ack, tx_sat, tx_chk_status}),
    .out_clk(up_clk), .out_data(tx_snap));

  // ------------------------------------------------------------ AXI shim
  up_axi #(.AXI_ADDRESS_WIDTH(16)) i_up_axi (
    .up_rstn(up_rstn), .up_clk(up_clk),
    .up_axi_awvalid(s_axi_awvalid), .up_axi_awaddr(s_axi_awaddr), .up_axi_awready(s_axi_awready),
    .up_axi_wvalid(s_axi_wvalid), .up_axi_wdata(s_axi_wdata), .up_axi_wstrb(s_axi_wstrb),
    .up_axi_wready(s_axi_wready), .up_axi_bvalid(s_axi_bvalid), .up_axi_bresp(s_axi_bresp),
    .up_axi_bready(s_axi_bready), .up_axi_arvalid(s_axi_arvalid), .up_axi_araddr(s_axi_araddr),
    .up_axi_arready(s_axi_arready), .up_axi_rvalid(s_axi_rvalid), .up_axi_rresp(s_axi_rresp),
    .up_axi_rdata(s_axi_rdata), .up_axi_rready(s_axi_rready),
    .up_wreq(up_wreq), .up_waddr(up_waddr), .up_wdata(up_wdata), .up_wack(up_wack),
    .up_rreq(up_rreq), .up_raddr(up_raddr), .up_rdata(up_rdata), .up_rack(up_rack));

endmodule

// One clear channel, AXI side. A write's mask is sent with a toggle (req);
// the source domain answers by toggling ack. mask, and dout (din taken on
// the same clock), hold still while the toggle is unanswered. A write
// meanwhile is queued and sent after the answer. pending: a clear sent or
// queued, not yet answered.
module argus_flags_req #(
  parameter W = 1,
  parameter D = 1
) (
  input  wire         clk,
  input  wire [W-1:0] wmask,    // the bits one write clears; 0 when no write
  input  wire         ack,      // from the source domain's snapshot
  input  wire [D-1:0] din,      // sent along with the mask
  output reg          req  = 1'b0,
  output reg  [W-1:0] mask = {W{1'b0}},
  output reg  [D-1:0] dout = {D{1'b0}},
  output wire         pending
);
  reg  [W-1:0] queued = {W{1'b0}};
  wire         busy   = req ^ ack;
  wire [W-1:0] next   = queued | wmask;

  always @(posedge clk)
    if (!busy && next != {W{1'b0}}) begin
      mask   <= next;
      dout   <= din;
      queued <= {W{1'b0}};
      req    <= ~req;
    end else
      queued <= next;

  assign pending = busy | (queued != {W{1'b0}});
endmodule
