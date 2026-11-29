// ARGUS-93 xsim bench for argus_spectrum (rungs S3 and S5): capture, timer,
// sequencer and FFT block together. It only drives and records;
// top_sim.py checks.
//
// Defines (xvlog -d): LOG2N; LCLK_PS (l_clk period in ps, 4 / fs in 2R2T);
// OFFB (chip B's valid, 0 to 3 l_clk after chip A's); TICK_CYCLES; TICKS
// (the run lasts TICKS + 1 timer periods, minus 10 clocks: TICKS ticks);
// M (samples per lane in lanes.hex); WIN_FILE. STALL: the DMA takes nothing
// from 1.0 to 3.5 timer periods. CLK_STOP: l_clk stops from 1.0 timer
// periods + 2000 clocks, for 1.5 periods.
//
// Each core's valid is one l_clk in 4 (KB, "HDL clocks"), chip A's at phase
// 0 and chip B's at phase OFFB. A lane carries its next sample from
// lanes.hex while its core's valid is high, and garbage otherwise. lanes.hex
// holds 8 x M words {Q[31:16], I[15:0]} as on the bus: RX lanes
// (CH0..CH3) then TX lanes. Written: out.hex (packet words), win.hex (the
// FFT core's input), pend.txt (the clock of each packet's last word).
//
// DMAC (rung S6): the real axi_dmac takes the stream, configured as in the
// block design (AXI stream source, 32 bits; AXI4 destination, 64 bits; both
// on the 250 MHz clock; not cyclic; no sync; 8 x 128 B of buffer). Its
// s_axis_xfer_req and s_axis_ready drive the block. A driver submits
// transfers of BLOCK_WORDS words back to back over AXI-Lite (the next one
// queued while the current one runs), as the IIO DMA buffer does, except
// from clock GAP_FROM to GAP_TO, when it submits none (a reader that falls
// behind). The memory accepts 7 cycles in 8 at random; out.hex is what it
// is written, in address order. axi_dmac's clocks: s_axi 100 MHz.
//
// Status (spec 3.7): 1000 clocks before the end, the block's status
// registers are read over AXI-Lite (100 MHz) into status.txt, one line per word: address, value and
// the bench's own count of the same thing at that moment (-1 if none).
`timescale 1ns/1ps

module tb_argus_spectrum;

`ifndef LOG2N
  `define LOG2N 10
`endif
`ifndef OFFB
  `define OFFB 0
`endif
  localparam LOG2N = `LOG2N;
  localparam N = 1 << LOG2N;
  localparam PW = N + 16;
  localparam M = `M;
  localparam [1:0] OFFB = `OFFB;
  localparam TICK = `TICK_CYCLES;

  reg clk = 1'b0;
  always #2 clk = ~clk;                  // 250 MHz
  reg rst = 1'b1;
  // Everything that drives the DUT comes from registers updated with
  // non-blocking assignments, so the DUT and the recorder see one value.
  reg [31:0] cycles = 32'd0;
  always @(posedge clk) cycles <= cycles + 1;

  // ---------------------------------------------------------------- l_clk
  reg lclk = 1'b0;
  reg stopped = 1'b0;
  initial forever begin
    #(`LCLK_PS / 2000.0);
    if (!stopped) lclk = ~lclk;
  end

  reg [31:0] mem [0:8*M-1];
  initial $readmemh("lanes.hex", mem);

  reg        go = 1'b0;                  // valids start at clock 300
  reg  [1:0] ph = 2'd0;
  integer    ga_rx = 0, gb_rx = 0, ga_tx = 0, gb_tx = 0;
  reg [31:0] junk = 32'h1357_9BDF;
  wire       va = go && ph == 2'd0;
  wire       vb = go && ph == OFFB;
  always @(posedge lclk) begin
    junk <= {junk[30:0], junk[31] ^ junk[21] ^ junk[1] ^ junk[0]};
    if (go) ph <= ph + 1'b1;
    if (va) begin ga_rx <= ga_rx + 1; ga_tx <= ga_tx + 1; end
    if (vb) begin gb_rx <= gb_rx + 1; gb_tx <= gb_tx + 1; end
  end
  function [31:0] lane(input integer l, input integer g);
    lane = mem[l * M + (g < M ? g : M - 1)];
  endfunction
  wire [31:0] rx0 = va ? lane(0, ga_rx) : junk, rx1 = va ? lane(1, ga_rx) : ~junk;
  wire [31:0] rx2 = vb ? lane(2, gb_rx) : junk, rx3 = vb ? lane(3, gb_rx) : ~junk;
  wire [31:0] tx0 = va ? lane(4, ga_tx) : junk, tx1 = va ? lane(5, ga_tx) : ~junk;
  wire [31:0] tx2 = vb ? lane(6, gb_tx) : junk, tx3 = vb ? lane(7, gb_tx) : ~junk;

  integer n_lclk = 0;                    // the bench's l_clk edges
  always @(posedge lclk) n_lclk <= n_lclk + 1;

  // ------------------------------------------------------------------ DUT
  // status master (used at the end)
  reg a_clk = 1'b0;
  always #5.0 a_clk = ~a_clk;            // 100 MHz
  reg  [15:0] a_araddr = 16'd0;
  reg         a_arvalid = 1'b0, a_awvalid = 1'b0, a_wvalid = 1'b0;
  wire        a_arready, a_rvalid;
  wire [31:0] a_rdata;
  wire       m_ready, xfer_req;
`ifndef DMAC
  reg m_ready_r = 1'b1;
  assign m_ready = m_ready_r;
  assign xfer_req = 1'b1;
`ifdef STALL
  always @(posedge clk) m_ready_r <= !(cycles + 1 >= TICK && cycles + 1 < TICK * 7 / 2);
`endif
`endif
  always @(posedge clk) begin
    if (cycles + 1 == 300) go <= 1'b1;
`ifdef CLK_STOP
    if (cycles + 1 == TICK + 2000) stopped <= 1'b1;
    if (cycles + 1 == TICK + 2000 + TICK * 3 / 2) stopped <= 1'b0;
`endif
  end
  wire        m_valid;
  wire [31:0] m_data;
  wire [31:0] packets_dropped, ticks_missed;
  wire        fft_error;

  argus_spectrum #(.LOG2N(LOG2N), .TICK_CYCLES(TICK), .WIN_FILE(`WIN_FILE)) dut (
    .clk(clk), .rst(rst), .l_clk(lclk),
    .adc_valid_a(va), .adc_data_a_i0(rx0[15:0]), .adc_data_a_q0(rx0[31:16]),
    .adc_data_a_i1(rx1[15:0]), .adc_data_a_q1(rx1[31:16]),
    .adc_valid_b(vb), .adc_data_b_i0(rx2[15:0]), .adc_data_b_q0(rx2[31:16]),
    .adc_data_b_i1(rx3[15:0]), .adc_data_b_q1(rx3[31:16]),
    .dac_valid_a(va), .dac_data_a_i0(tx0[15:0]), .dac_data_a_q0(tx0[31:16]),
    .dac_data_a_i1(tx1[15:0]), .dac_data_a_q1(tx1[31:16]),
    .dac_valid_b(vb), .dac_data_b_i0(tx2[15:0]), .dac_data_b_q0(tx2[31:16]),
    .dac_data_b_i1(tx3[15:0]), .dac_data_b_q1(tx3[31:16]),
    .xfer_req(xfer_req), .m_axis_valid(m_valid), .m_axis_ready(m_ready), .m_axis_data(m_data),
    .packets_dropped(packets_dropped), .fft_error(fft_error), .ticks_missed(ticks_missed),
    .s_axi_aclk(a_clk), .s_axi_aresetn(!rst),
    .s_axi_awvalid(a_awvalid), .s_axi_awaddr(16'd0), .s_axi_awprot(3'd0), .s_axi_awready(),
    .s_axi_wvalid(a_wvalid), .s_axi_wdata(32'd0), .s_axi_wstrb(4'hf), .s_axi_wready(),
    .s_axi_bvalid(), .s_axi_bresp(), .s_axi_bready(1'b1),
    .s_axi_arvalid(a_arvalid), .s_axi_araddr(a_araddr), .s_axi_arprot(3'd0),
    .s_axi_arready(a_arready), .s_axi_rvalid(a_rvalid), .s_axi_rresp(), .s_axi_rdata(a_rdata),
    .s_axi_rready(1'b1));

  // --------------------------------------------------------------- record
  integer fo, fw, fp, words = 0, sent = 0;
  initial begin
    fo = $fopen("out.hex", "w");
    fw = $fopen("win.hex", "w");
    fp = $fopen("pend.txt", "w");
  end
  always @(posedge clk) begin
    if (m_valid && m_ready) begin
`ifndef DMAC
      $fdisplay(fo, "%08x", m_data);
      words = words + 1;
`endif
      sent = sent + 1;
      if (sent % PW == 0) $fdisplay(fp, "%0d", cycles);
    end
    if (dut.i_fft.v4 && dut.i_fft.fft_s_ready) $fdisplay(fw, "%08x", dut.i_fft.y4);
  end

`ifdef DMAC
  // ------------------------------------------------- S6: axi_dmac, memory
`ifndef GAP_FROM
  `define GAP_FROM 0
`endif
`ifndef GAP_TO
  `define GAP_TO 0
`endif
  localparam BLOCK_BYTES = `BLOCK_WORDS * 4;
  reg s_clk = 1'b0;
  always #5.0 s_clk = ~s_clk;
  wire resetn = !rst;

  reg  [10:0] s_awaddr = 0;
  reg         s_awvalid = 0;
  wire        s_awready;
  reg  [31:0] s_wdata = 0;
  reg         s_wvalid = 0;
  wire        s_wready;
  wire        s_bvalid;
  reg  [10:0] s_araddr = 0;
  reg         s_arvalid = 0;
  wire        s_arready;
  wire        s_rvalid;
  wire [31:0] s_rdata;

  task wr(input [10:0] a, input [31:0] d);
    begin
      @(posedge s_clk);
      s_awaddr <= a; s_awvalid <= 1'b1; s_wdata <= d; s_wvalid <= 1'b1;
      fork
        begin @(posedge s_clk); while (!s_awready) @(posedge s_clk); s_awvalid <= 1'b0; end
        begin @(posedge s_clk); while (!s_wready) @(posedge s_clk); s_wvalid <= 1'b0; end
      join
      while (!s_bvalid) @(posedge s_clk);
    end
  endtask

  task rd(input [10:0] a, output [31:0] d);
    begin
      @(posedge s_clk);
      s_araddr <= a; s_arvalid <= 1'b1;
      @(posedge s_clk); while (!s_arready) @(posedge s_clk);
      s_arvalid <= 1'b0;
      while (!s_rvalid) @(posedge s_clk);
      d = s_rdata;
    end
  endtask

  // memory: AW and W ready 7 cycles in 8; addresses must follow each other
  wire [31:0] awaddr;
  wire [7:0]  awlen;
  wire        awvalid;
  wire [63:0] wdata;
  wire [7:0]  wstrb;
  wire        wvalid, wlast, bready;
  reg         rnd_aw = 1'b1, rnd_w = 1'b1;
  reg  [15:0] b_pending = 0;
  wire        bvalid = b_pending != 0;
  reg  [31:0] next_aw = 32'h1000_0000;
  integer     aw_jumps = 0, bad_strb = 0;
  always @(posedge clk) begin
    rnd_aw <= ($random & 7) != 0;
    rnd_w <= ($random & 7) != 0;
    b_pending <= b_pending + (wvalid && rnd_w && wlast) - (bvalid && bready);
    if (awvalid && rnd_aw) begin
      if (awaddr != next_aw) aw_jumps = aw_jumps + 1;
      next_aw = awaddr + (awlen + 1) * 8;
    end
    if (wvalid && rnd_w) begin
      if (wstrb !== 8'hff) bad_strb = bad_strb + 1;
      $fdisplay(fo, "%08x", wdata[31:0]);
      $fdisplay(fo, "%08x", wdata[63:32]);
      words = words + 2;
    end
  end

  axi_dmac #(
    .ID(0), .DMA_TYPE_SRC(1), .DMA_TYPE_DEST(0), .CYCLIC(0), .SYNC_TRANSFER_START(0),
    .AXI_SLICE_SRC(0), .AXI_SLICE_DEST(0), .DMA_2D_TRANSFER(0),
    .DMA_DATA_WIDTH_SRC(32), .DMA_DATA_WIDTH_DEST(64), .CACHE_COHERENT(1),
    .DMA_AXI_ADDR_WIDTH(32), .FIFO_SIZE(8), .MAX_BYTES_PER_BURST(128),
    .ASYNC_CLK_REQ_SRC(1), .ASYNC_CLK_SRC_DEST(0), .ASYNC_CLK_DEST_REQ(1),
    .ALLOW_ASYM_MEM(1)                 // set by library/axi_dmac/bd/bd.tcl in a block design
  ) i_dmac (
    .s_axi_aclk(s_clk), .s_axi_aresetn(resetn),
    .s_axi_awvalid(s_awvalid), .s_axi_awaddr(s_awaddr), .s_axi_awready(s_awready), .s_axi_awprot(3'b0),
    .s_axi_wvalid(s_wvalid), .s_axi_wdata(s_wdata), .s_axi_wstrb(4'hf), .s_axi_wready(s_wready),
    .s_axi_bvalid(s_bvalid), .s_axi_bresp(), .s_axi_bready(1'b1),
    .s_axi_arvalid(s_arvalid), .s_axi_araddr(s_araddr), .s_axi_arready(s_arready), .s_axi_arprot(3'b0),
    .s_axi_rvalid(s_rvalid), .s_axi_rready(1'b1), .s_axi_rresp(), .s_axi_rdata(s_rdata),
    .irq(), .sync(1'b0),
    .m_dest_axi_aclk(clk), .m_dest_axi_aresetn(resetn),
    .m_dest_axi_awaddr(awaddr), .m_dest_axi_awlen(awlen), .m_dest_axi_awsize(), .m_dest_axi_awburst(),
    .m_dest_axi_awprot(), .m_dest_axi_awcache(), .m_dest_axi_awvalid(awvalid), .m_dest_axi_awready(rnd_aw),
    .m_dest_axi_wdata(wdata), .m_dest_axi_wstrb(wstrb), .m_dest_axi_wready(rnd_w),
    .m_dest_axi_wvalid(wvalid), .m_dest_axi_wlast(wlast),
    .m_dest_axi_bvalid(bvalid), .m_dest_axi_bresp(2'b00), .m_dest_axi_bready(bready), .m_dest_axi_bid(1'b0),
    .m_dest_axi_arready(1'b0), .m_dest_axi_rvalid(1'b0), .m_dest_axi_rresp(2'b00),
    .m_dest_axi_rdata(64'b0), .m_dest_axi_rid(1'b0), .m_dest_axi_rlast(1'b0),
    .m_src_axi_aclk(1'b0), .m_src_axi_aresetn(1'b0), .m_sg_axi_aclk(1'b0), .m_sg_axi_aresetn(1'b0),
    .s_axis_aclk(clk), .s_axis_ready(m_ready), .s_axis_valid(m_valid), .s_axis_data(m_data),
    .s_axis_strb(4'hf), .s_axis_keep(4'hf), .s_axis_user(1'b1), .s_axis_id(8'd0), .s_axis_dest(4'd0),
    .s_axis_last(1'b0), .s_axis_xfer_req(xfer_req));

  // xfer_req: count its falls while a transfer is queued behind the current one
  integer xfer_falls = 0;
  reg     xfer_d = 1'b0;
  always @(posedge clk) begin
    xfer_d <= xfer_req;
    if (xfer_d && !xfer_req) xfer_falls = xfer_falls + 1;
  end

  // the driver
  reg [31:0] r;
  reg [31:0] dest = 32'h1000_0000;
  integer    xfers = 0;
  wire       in_gap = cycles >= `GAP_FROM && cycles < `GAP_TO;
  initial begin
    @(posedge resetn);
    repeat (10) @(posedge s_clk);
    wr(11'h400, 32'h1);                         // CONTROL: enable
    forever begin
      while (in_gap) @(posedge s_clk);
      wr(11'h410, dest);                        // DEST_ADDRESS
      wr(11'h418, BLOCK_BYTES - 1);             // X_LENGTH
      wr(11'h40c, 32'h0);                       // FLAGS: not cyclic, no TLAST
      wr(11'h408, 32'h1);                       // TRANSFER_SUBMIT
      xfers = xfers + 1;
      dest = dest + BLOCK_BYTES;
      r = 1;
      while (r[0]) rd(11'h408, r);              // queued: wait for its start
    end
  end
`endif

  // ------------------------------------------------- status, over AXI-Lite
  task srd(input [13:0] word, output [31:0] d);
    begin
      @(posedge a_clk);
      a_araddr <= {word, 2'b00}; a_arvalid <= 1'b1;
      @(posedge a_clk); while (!a_arready) @(posedge a_clk);
      a_arvalid <= 1'b0;
      while (!a_rvalid) @(posedge a_clk);
      d = a_rdata;
    end
  endtask
  integer fs_, wi;
  reg [31:0] sv;
  task status_dump;
    begin
      fs_ = $fopen("status.txt", "w");
      for (wi = 0; wi < 48; wi = wi + 1) begin
        if (wi == 0 || wi == 3 || (wi >= 16 && wi < 31) || (wi >= 32 && wi < 41)) begin
          srd(wi, sv);
          $fdisplay(fs_, "%0d %0d %0d", wi, sv,
                    wi == 18 ? cycles : wi == 33 ? n_lclk : wi == 34 ? ga_rx : wi == 35 ? ga_tx :
                    wi == 36 ? gb_rx : wi == 37 ? gb_tx : -1);
        end
      end
      $fdisplay(fs_, "sent %0d", sent);
      $fclose(fs_);
    end
  endtask

  initial begin
    // as long as the board's reset (proc_sys_reset holds it far longer than
    // 16 clocks: the FFT core's configuration FIFO, argus_spectrum_fft.v)
    repeat (100) @(posedge clk);
    rst <= 1'b0;
    wait (cycles >= (`TICKS + 1) * TICK - 1000);   // every set done, the next tick not yet
    status_dump;                                   // about 450 clocks
    wait (cycles >= (`TICKS + 1) * TICK - 10);
    @(posedge clk);
    $fclose(fo); $fclose(fw); $fclose(fp);
    $display("TB: %0d words out, %0d cycles, ticks_missed %0d, packets_dropped %0d, fft_error %0d",
             words, cycles, ticks_missed, packets_dropped, fft_error);
`ifdef DMAC
    $display("TB: DMAC %0d transfers submitted, xfer_req fell %0d times, address jumps %0d, partial strobes %0d",
             xfers, xfer_falls, aw_jumps, bad_strb);
`endif
    $display("TB: done");
    $finish;
  end

endmodule
